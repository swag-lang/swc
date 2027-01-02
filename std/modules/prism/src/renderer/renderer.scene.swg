#global public

using Core, Core.Math

// Authored bindings acquired before the active scene is released.
private struct SceneBindings
{
    samplers:       Array!{SamplerHandle}
    samplerEntries: Array!{Descriptor}
    colorTextures:  Array!{TextureHandle}
    colorEntries:   Array!{Descriptor}
    dataTextures:   Array!{TextureHandle}
    dataEntries:    Array!{Descriptor}
    textureBytes:   u64
    decodedImages:  Array!{maybe *DecodedImageCook}
    needsPlaceholders: bool                  // Some images show a neutral texture until they are published.
}

// Owns the decoded pixels until the streaming loader finishes or cancels the cook.
internal struct DecodedImageCook
{
    image:   Pixel.Image                  // Snapshot when the caller does not share the scene.
    scene:   Shared!{Scene}               // A view retains its scene without copying its pixels.
    index:   u32
    cutoffs: MaskCutoffs
    cook:    bool
    color:   bool
    data:    bool
    memory:  Shared!{Cook.MemoryCharge}    // Charge for an owned snapshot, if any.
}

// What a primitive of the scene needs before its turn in the catalog of primitives, prepared beside the others.
#[Swag.NoCopy]
private struct PreparedPrimitive
{
    mesh:      maybe *const Mesh
    primitive: maybe *const Primitive
    bounds:    Bounds
    scales:    [4] f32
    eager:     StreamedMesh       // Streamed from its decoded source when it has indices.
    layout:    GeometryLayout     // Vertex streams of that source.
}

// How the vertex streams of a primitive are laid out.
private struct GeometryLayout
{
    extraSets:   u32
    hasColors:   bool
    flatNormals: bool
}

// Authored geometry awaiting publication. The GPU buffers are complete. Only
// accepted eager cooks keep a CPU snapshot, charged to their workspace budget.
private struct SceneGeometry
{
    primitives:  Array!{GpuPrimitive}
    meshFirst:   Array!{u32}
    meshBoxes:   Array!{Bounds}
    eagerMeshes: Array!{StreamedMesh}
    texelScales: Array!{#type [4] f32}
    bytes:       u64
}

impl Renderer
{
    // Copies the geometry, images, samplers and materials of `scene` to the GPU, replacing the
    // previous scene, and compiles the pipelines its materials need. Each view starts its
    // temporal effects with the new scene. Authored geometry, textures and samplers
    // are acquired before releasing the previous scene.
    //
    // Missing normals are computed from the faces, and missing tangents from the faces and the
    // first texture coordinates. Only the images that materials use are copied, using the authored levels in [[Prism.Scene.compressedImages]] when the
    // device samples their format. The scene is not retained: draw it with a [[Prism.RenderWorld]] extracted
    // from the same scene.
    //
    // Decoded images are prepared asynchronously. A neutral texture is visible until the image
    // is published by a later frame or by [[Prism.Renderer.serviceStreaming]]. When texture cooking
    // is enabled, the worker cooks the mip chain; otherwise the device builds it from level zero.
    // The renderer copies the source pixels before returning;
    // if their memory cannot be reserved, upload fails without replacing the active scene.
    // Compile-time execution has no workers and refuses a scene that needs this preparation.
    //
    // Images the importer left in their files ([[Prism.Scene.imageFiles]]) are streamed instead:
    // each is drawn with a neutral texel until the smallest levels of its file arrive, then gains
    // its finer levels over the following frames, level zero last, read and decoded in the
    // background, those the frames show most magnified first, within a budget of GPU memory
    // ([[Prism.Renderer.imageStreamingStats]], [[Prism.Renderer.setImagePriority]],
    // [[Prism.Renderer.setImageMemoryBudget]]).
    // KTX2 files stream by level, as blocks the device samples when it can; other files arrive
    // whole, with a mip chain the device builds.
    //
    // Primitives whose geometry the importer left in its files ([[Prism.Primitive.deferred]]) are
    // not drawn until it arrives: their byte ranges are read and decoded in the background, meshopt
    // views and Draco primitives on workers, and each frame writes the primitives ready within the
    // budget of [[Prism.Renderer.setMeshUploadBudget]] ([[Prism.Renderer.meshStreamingStats]],
    // [[Prism.Renderer.setMeshPriority]]). Ray-traced passes only see the primitives resident at
    // upload. Eligible meshes that are already decoded are drawable at upload. When mesh cooking
    // is enabled, their cluster hierarchies arrive in the background. Their uploaded geometry
    // remains available if the cook cannot run within the cache or CPU memory budgets.
    mtd upload(scene: *const Scene)->void fail => try .upload(scene, [])

    // Uploads the scene once for the supplied view settings, including their traced passes.
    //
    // Supply the settings of views that use emissive lighting, traced reflections or
    // probe lighting. Settings may otherwise vary between subsequent draws. The renderer copies
    // the scene data and borrows the settings for this call.
    mtd upload(scene: *const Scene, viewSettings: [..] const RenderSettings) fail
    {
        .finishFrames()
        try .uploadScene(scene, viewSettings)
    }

    // Takes a scene and uploads it without copying the pixels of pending image cooks.
    //
    // Extract a [[Prism.RenderWorld]] before moving `scene` here. The renderer keeps the
    // scene only while its background cooks need it. The scene is consumed even when
    // upload fails; a memory shortage can leave its cooks queued while frames continue.
    // Decoded images use neutral textures until their background preparation is published.
    // Compile-time execution has no workers and refuses scenes needing this preparation.
    // `viewSettings` has the same purpose as in [[Prism.Renderer.upload]].
    mtd uploadOwned(scene: #move Scene, viewSettings: [..] const RenderSettings = []) fail
    {
        .finishFrames()
        let owner = Shared!{Scene}.create(#move scene)
        try .uploadScene(unwrap owner.get(), viewSettings, sharedScene: owner)
    }

    // Uploads `scene` as [[Prism.Renderer.upload]] does, without waiting for the frames in flight,
    // which must read nothing of the scene it replaces: a frame calls it from the job it runs
    // before the others ([[Prism.Renderer.renderPrepared]]), once the frame before has completed.
    internal mtd uploadScene(scene: *const Scene, viewSettings: [..] const RenderSettings = [], profileParent: ProfileJob = {}, sharedScene: Shared!{Scene} = {}) fail
    {
        try scene.validateTerrainMaterials()
        try scene.validateBakedIrradiance()
        try scene.validateReflectionCaptures()
        if not scene.bakedLightVolume.indirection.isEmpty() and not scene.bakedLightVolume.isValid()
        {
            fail Core.Errors.InvalidFormatError{"Invalid baked light volume."}
        }

        let uses = imageUsage(scene)
        // The active scene keeps its material bindings during preparation of their replacements.
        if .device is Gpu.IDescriptorAdmission as admission
        {
            try admission.requireFreeDescriptors(.Sampler, scene.samplers.count)
            var textures = 0_u64
            for use, index in uses where scene.images[index].width > 0
            {
                textures += use.color ? 1 : 0
                textures += use.data ? 1 : 0
            }

            try admission.requireFreeDescriptors(.Texture, textures)
        }

        let features = .device.features()
        var animated = findAnimatedMaterials(scene)
        var geometry: SceneGeometry
        scope
        {
            let preparing = .frameProfiler.beginJob("prepare scene geometry", profileParent)
            defer .frameProfiler.endJob(preparing)
            geometry = try .prepareSceneGeometry(scene, animated.toSlice(), uses.toSlice())
        }
        defer #fail .releasePreparedSceneGeometry(ref geometry)
        var bindings: SceneBindings
        scope
        {
            let preparing = .frameProfiler.beginJob("prepare scene bindings", profileParent)
            defer .frameProfiler.endJob(preparing)
            bindings = try .prepareSceneBindings(scene, uses.toSlice(), features, sharedScene)
        }
        defer
        {
            for source in bindings.decodedImages
            {
                Memory.delete(source)
            }
        }

        .releaseScene(keepPlaceholders: bindings.needsPlaceholders)
        defer #fail .releaseScene()
        .primitives     = #move geometry.primitives
        .meshFirst      = #move geometry.meshFirst
        .eagerMeshBytes = geometry.bytes
        .brdfRetryAt    = 0
        .studioRetryAt  = 0
        .solarRetryAt   = 0
        .samplers       = #move bindings.samplers
        .samplerEntries = #move bindings.samplerEntries
        .colorTextures  = #move bindings.colorTextures
        .colorEntries   = #move bindings.colorEntries
        .dataTextures   = #move bindings.dataTextures
        .dataEntries    = #move bindings.dataEntries
        .uploadedTextureBytes = bindings.textureBytes

        // Images the importer left in their files stream in over the following frames.
        scope
        {
            let starting = .frameProfiler.beginJob("start scene streaming", profileParent)
            defer .frameProfiler.endJob(starting)
            try .startStreaming(scene, uses.toSlice(), texelScales: geometry.texelScales.toSlice(), decodedImages: bindings.decodedImages.toSlice())
        }
        let describing = .frameProfiler.beginJob("upload scene tables", profileParent)
        .bakedIrradianceTable.describe(me, scene)
        try .bakedLightVolume.upload(me, ref scene.bakedLightVolume)
        .uploadedTextureBytes += .bakedLightVolume.bytes
        try .reflectionCaptureTable.upload(me, scene)
        .uploadedTextureBytes += .reflectionCaptureTable.bytes
        if .lightingFallbacks and not scene.reflectionCaptures.isEmpty()
        {
            .reflectionCaptureSources.placements = scene.reflectionCaptures
            .reflectionCaptureSources.cubes.resize(scene.reflectionCubes.count)
            for ref capture in scene.reflectionCaptures where capture.intensity > 0
            {
                let source = ref scene.reflectionCubes[capture.cube]
                let copy   = ref .reflectionCaptureSources.cubes[capture.cube]
                if copy.pixels.isEmpty() and features.samplesFormat(source.format)
                {
                    deref copy = deref source
                }
            }
        }

        // Scene materials keep their index; the default material moves after them.
        try .uploadDecals(scene)
        .materials.clear()
        .shaderMaps.clear()
        .materialTable.clear()
        .materials.reserve(scene.materials.count + 1)
        .materialTable.reserve(scene.materials.count + 1)
        for material in scene.materials
        {
            .addMaterial(scene, material)
        }

        .addMaterial(scene, {})
        .animatedMaterials = #move animated
        .materialRevision  = 0
        for ref material in .animatedMaterials
        {
            let reached = .gpuMaterial(scene, material.reach)
            let gpu     = ref .materials[material.index]
            gpu.key         = reached.key
            gpu.transparent = reached.transparent
            .thinShadows    = .thinShadows or material.filters
        }

        .defaultMaterial = cast(u32, scene.materials.count)

        const LayoutBits = ShaderKey.PrimitiveMask | ShaderKey.FlatNormalBit | ShaderKey.LevelFadeBit
        for ref primitive in .primitives
        {
            primitive.key = .materials[primitive.material].key | (primitive.key & LayoutBits)
        }

        if geometry.eagerMeshes.count
        {
            .ensureMeshStreaming().meshes = #move geometry.eagerMeshes
        }

        for mesh in scene.meshes
        {
            for primitive in mesh.primitives
            {
                try .deformation.addPrimitive(.device, primitive)
            }
        }

        try .marks.append(.device, scene, 0, 0, .defaultMaterial)
        try .deformation.addSkins(.device, scene)

        .frameProfiler.endJob(describing)

        // The probes trace with ray queries wherever the device has them, whatever the quality
        // level. A blended material also requests hardware visibility, which changes nothing
        // in the traversal of the probes.
        let probesSupported      = GlobalIllumination.isSupported(.device)
        let reflectionsSupported = TracedReflections.supports(features)
        var blended              = false
        if RayTracingScene.isSupported(.device) and ScreenSpaceLighting.supports(features)
        {
            for ref material in scene.materials where material.alphaMode == .Blend and not material.unlit
            {
                blended = true
                break
            }
        }

        var hardware   = false
        var probesUsed = false
        var proxyBound = -1_f32
        .probeSceneBounds = {}
        .probeRayQueries  = false
        .topPending       = false
        if RayScene.isSupported(.device)
        {
            // Every traced view measures its proxies against the same scene, whatever their order.
            // Auto may be selected after upload. Keep the scene fit even when
            // the uploaded view starts with a fixed spacing.
            for index in viewSettings.count + 1 where probesSupported
            {
                let settings = index == viewSettings.count ? .settings : viewSettings[index]
                if settings.globalIllumination.enabled
                {
                    .probeSceneBounds = scene.placedBounds(geometry.meshBoxes.toSlice())
                    break
                }
            }

            for index in viewSettings.count + 1
            {
                let settings   = index == viewSettings.count ? .settings : viewSettings[index]
                let usesProbes = settings.globalIllumination.enabled and probesSupported
                probesUsed = probesUsed or usesProbes
                let blendShadows = blended and
                                   usesProbes and
                                   settings.screenSpace.enabled and
                                   settings.screenSpace.occlusion.enabled and
                                   settings.screenSpace.occlusion.radius > 0
                let tracedLighting = settings.emissiveLights or (settings.tracedReflections.enabled and reflectionsSupported)
                let probeQueries   = usesProbes and features.rayQuery and RayTracingScene.isSupported(.device)
                .probeRayQueries = .probeRayQueries or probeQueries or (tracedLighting and features.rayQuery)
                hardware         = hardware or tracedLighting or blendShadows or probeQueries
                if tracedLighting or usesProbes
                {
                    let probes = settings.globalIllumination
                    let bound  = Math.max(probes.proxyError, 0) * sceneProbeSpacing(probes, .probeSceneBounds)
                    proxyBound = proxyBound < 0 ? bound : Math.min(proxyBound, bound)
                }
            }
        }

        let traced = proxyBound >= 0

        // Primitives the importer left in their files stream in over the following frames; a
        // traced scene takes their proxy levels as they arrive.
        .streamingProxyBound = proxyBound
        if let device = .deferredPipelines where device.usesFallbackShaders()
        {
            try .queueStreamedBaseMaterials(scene)
        }

        scope
        {
            let starting = .frameProfiler.beginJob("start mesh streaming", profileParent)
            defer .frameProfiler.endJob(starting)
            .startMeshStreaming(scene, proxyBound, variantMaterialCount: .defaultMaterial)
        }

        if traced
        {
            let tracing = .frameProfiler.beginJob("upload traced scene", profileParent)
            defer .frameProfiler.endJob(tracing)
            var deferred = false
            if let streaming = .meshStreaming
            {
                for mesh in streaming.meshes where mesh.file or mesh.eagerIndices
                {
                    deferred = true
                    break
                }
            }

            // A scene that streams already enters by parts: none of them has to hold its first frame.
            try .rayScene.upload(.device, scene, me, later: deferred and .deferredPipelines != null)
            if hardware and RayTracingScene.isSupported(.device)
            {
                if let vulkan = .deferredPipelines where .interactiveAccelerationWarmup and
                                                         vulkan.nativeAccelerationNeedsWarmup() and
                                                         shadersOf(vulkan).canCompile()
                {
                    // This Intel driver spends much longer compiling the fast-trace builder.
                    // For a small scene, favor construction latency over BVH traversal throughput.
                    let fastBuild = .rayScene.triangles.count <= RayTracingScene.FastBuildTriangleLimit
                    try .rayStructures.build(.device, ref .rayScene, fastBuild)
                    if let cache = .cookCache where fastBuild and
                                                    not deferred and
                                                    scene.skins.isEmpty() and
                                                    scene.animations.isEmpty()
                    {
                        .rayStructures.readAccelerationCook(cache, vulkan, scene, ref .rayScene, .cooking.onDemand)
                    }

                    if .rayStructures.cook.bytes.isEmpty()
                    {
                        // The streaming worker records real bottom levels. The first top level
                        // still needs to be safe to record on the frame thread.
                        let topOnly = deferred and .rayStructures.building.isEmpty()
                        catch vulkan.prepareAccelerationWarmup(viewPipelineObserver(.activity), fastBuild, topOnly: topOnly)
                    }
                }
                else
                {
                    try .rayStructures.build(.device, ref .rayScene)
                }
            }

            if let vulkan = .deferredPipelines where .settings.tracedReflections.enabled and
                                                     TracedReflections.supports(vulkan.features()) and
                                                     (.rayStructures.isBuilt() or not vulkan.features().rayQuery)
            {
                let factors = GlobalIllumination.factorTrace(ref .rayScene) and not .rayScene.hasLights()
                let emitters = GlobalIllumination.emitterFactorTrace(ref .rayScene, preparing: true)
                TracedReflections.prepareTrace(vulkan, .rayStructures.isBuilt(), .rayScene.traceMaterials, factors: factors,
                                               unlit: .rayScene.onlyUnlitSurfaces(), emitterFactors: emitters)
            }

            if let vulkan = .deferredPipelines where .settings.screenSpace.enabled and
                                                     .settings.screenSpace.diffuse.enabled and
                                                     .settings.screenSpace.diffuse.finalGather != .Off and
                                                     probesUsed
            {
                let factors  = GlobalIllumination.factorTrace(ref .rayScene) and not .rayScene.hasLights()
                let emitters = GlobalIllumination.emitterFactorTrace(ref .rayScene, preparing: true)
                ScreenSpaceLighting.prepareGather(vulkan, .rayScene.traceMaterials, factors: factors,
                                                  unlit: .rayScene.onlyUnlitSurfaces(), emitterFactors: emitters)
            }

            if let vulkan = .deferredPipelines where probesUsed
            {
                let rayQueries = .probeRayQueries and .rayStructures.isBuilt()
                GlobalIllumination.prepareTracePipeline(vulkan, ref .rayScene, rayQueries)
            }
        }

        .emissiveLighting.restart()
        .refreshCullEligibility()

        .drawSamples = Math.max(.settings.samples, 1)
        if let device = .deferredPipelines where .settings.emissiveLights and .rayScene.uploaded
        {
            for pass in cast(u32, EmissiveLighting.PassCount)
            {
                device.prepareComputePipeline(EmissiveLighting.pipelineDesc(device, pass))
            }
        }

        // Resident geometry already has its final vertex layout.
        for index in .primitives.count where .primitives[index].indexCount
        {
            try .prepareMaterialPipeline(cast(u32, index))
        }

        // An animated surface can cast an opaque shadow at one time and filter light at another.
        for ref material in .animatedMaterials where material.filters
        {
            for index in .primitives.count where .primitives[index].indexCount and .primitives[index].material == material.index
            {
                let deformed = .deformation.deforms(cast(u32, index))
                discard try .pipelineFor(ref .primitives[index], .Shadow, false, deformed)
                discard try .pipelineFor(ref .primitives[index], .ShadowFilter, false, deformed)
            }
        }
    }

    // Deferred geometry describes its vertex inputs before any buffers arrive.
    // Prime the shared variants used by both the ordinary and visibility-buffer passes.
    mtd queueStreamedBaseMaterials(scene: *const Scene) fail
    {
        let savedSamples = .drawSamples
        let savedVisibility  = .visibilityInGBuffer
        defer
        {
            .drawSamples         = savedSamples
            .visibilityInGBuffer = savedVisibility
        }

        let screen = .settings.screenSpace.enabled and ScreenSpaceLighting.supports(.device.features())
        .drawSamples = Math.max(.settings.samples, 1)
        let visibility = .supportsVisibilityBuffer()
        .visibilityInGBuffer = screen and visibility and .device.features().maxColorImages >= 4
        var queued: HashSet!{u64}
        var index = 0_u32
        for mesh in scene.meshes
        {
            for ref primitive in mesh.primitives
            {
                let current = index
                index += 1
                if primitive.deferred.isEmpty() or primitive.deferred.hlod
                {
                    continue
                }

                let material = .primitives[current].material
                let deformed = .deformation.deforms(current)
                let key      = .primitives[current].key
                let coverage = key & (ShaderKey.PrimitiveMask | ShaderKey.FlatNormalBit | ShaderKey.DoubleSidedBit |
                                      (3_u64 << ShaderKey.AlphaShift))
                let transparent = .materials[material].transparent
                let id = coverage | (deformed ? ShaderKey.DeformedBit : 0)
                if transparent or queued.contains(id)
                {
                    continue
                }

                discard queued.add(id)
                var base = GpuPrimitive{material: material, key: key, pipelines: Unresolved}
                discard try .pipelineFor(ref base, .Depth, false, deformed, baseOnly: true)
                discard try .pipelineFor(ref base, .Opaque, false, deformed, baseOnly: true)
                if screen
                {
                    discard try .pipelineFor(ref base, .GBuffer, false, deformed, baseOnly: true, plainGBuffer: true)
                }

                if visibility
                {
                    discard try .pipelineFor(ref base, .Visibility, false, deformed, baseOnly: true)
                    if .visibilityInGBuffer and not deformed and .materialOnce and .device.features().independentColorWrites
                    {
                        discard try .pipelineFor(ref base, .Visibility, false, false, motionOnly: true)
                    }
                }
            }
        }
    }

    internal mtd mountWorldPack(pack: *const WorldPack) fail
    {
        let scene = ref pack.scene
        if pack.path.isEmpty() or scene.meshes.isEmpty()
        {
            fail Errors.BadParameterError{"a mounted world pack needs a loaded mesh catalog"}
        }

        var primitiveCount = .primitives.count
        for mesh in scene.meshes
        {
            primitiveCount += mesh.primitives.count
        }

        if primitiveCount >= Swag.U32.Max or
           .meshFirst.count + scene.meshes.count >= Swag.U32.Max or
           .materials.count + scene.materials.count >= Swag.U32.Max or
           .colorTextures.count + scene.images.count >= Swag.U32.Max or
           .samplers.count + scene.samplers.count >= Swag.U32.Max
        {
            fail Errors.OverflowError{"the mounted world catalog exceeds the renderer index range"}
        }

        // Prepare the only GPU objects needed to register the catalog. A failed preparation
        // leaves the renderer catalogs and existing instance indices untouched.
        let usage = imageUsage(scene)
        if scene.images.count
        {
            for kind in TexturePlaceholder
            {
                discard try .imagePlaceholder(kind)
            }
        }

        var samplers: Array!{SamplerHandle}
        var entries:  Array!{Descriptor}
        defer #fail releaseSceneSamplers(.device, samplers.toSlice(), entries.toSlice())
        try .selectMapSampler()
        try acquireSceneSamplers(.device, scene.samplers.toSlice(), .mapSampler.anisotropy, ref samplers, ref entries)

        let markSets   = .marks.sets.count
        let markRanges = .marks.ranges.count
        try .marks.append(.device, scene, cast(u32, .meshFirst.count - 1), cast(u32, .materials.count), .defaultMaterial)
        defer #fail .marks.truncate(.device, markSets, markRanges)
        if not .packFiles
        {
            .packFiles       = Memory.new!{Streaming.FileSource}()
            deref .packFiles = Streaming.FileSource.create()
        }

        let source = Memory.new!{Streaming.Pack.Source}()
        source.open(pack.index, pack.path.toString(), .packFiles)
        .packSources.add(source)

        let firstImage     = cast(u32, .colorTextures.count)
        let firstSampler   = cast(u32, .samplers.count)
        let firstMaterial  = cast(u32, .materials.count)
        let firstPrimitive = cast(u32, .primitives.count)
        .colorTextures.resize(firstImage + scene.images.count)
        .dataTextures.resize(firstImage + scene.images.count)
        .colorEntries.resize(firstImage + scene.images.count)
        .dataEntries.resize(firstImage + scene.images.count)
        try .startStreaming(scene, usage.toSlice(), firstImage, firstMaterial, firstPrimitive, source)
        .samplers.add(samplers.toSlice())
        .samplerEntries.add(entries.toSlice())
        .materials.reserve(.materials.count + scene.materials.count)
        .materialTable.reserve(.materialTable.count + scene.materials.count)
        for material in scene.materials
        {
            .addMaterial(scene, material, firstImage, firstSampler, firstMaterial)
        }

        .appendStreamedMeshes(scene, firstMaterial, scene.materials.count, source)
    }

    // Pack meshes use the new materials of the pack. HLOD regions bind to the
    // original scene's material slots and read ordinary file ranges.
    internal mtd appendStreamedMeshes(scene: *const Scene, firstMaterial: u32, materialCount: u64, source: maybe Streaming.ISource, ownedMeshes: [..] Mesh = [])
        where ends .cullMeshes
        where ends .cullPrimitives
        where ends .deformation.primitives
        where ends .meshFirst
        where ends .primitives
    {
        let firstPrimitive = cast(u32, .primitives.count)
        discard .meshFirst.popBack()
        for mesh in scene.meshes
        {
            .meshFirst.add(cast(u32, .primitives.count))
            for primitive in mesh.primitives
            {
                let material = primitive.material < materialCount ? firstMaterial + primitive.material : .defaultMaterial
                .primitives.add(GpuPrimitive{material: material, center: primitive.bounds().center()})
                .primitives.backPtr().pipelines = Unresolved
                if not primitive.deferred.isEmpty()
                {
                    setDeferredStreams(.primitives.backPtr(), ref primitive.deferred, .materials[material].key)
                }

                .deformation.primitives.add({})
            }
        }

        .meshFirst.add(cast(u32, .primitives.count))
        .startMeshStreaming(scene, .streamingProxyBound, firstPrimitive, source, ownedMeshes)

        // Streamed meshes never join the classic GPU instance buckets. Their primitive slots
        // still need to reach refreshClusterSeeds when a cluster root becomes resident.
        .cullPrimitives.resize(.primitives.count)
        .cullMeshes.resize(.meshFirst.count - 1)
        .cullRevision += 1
        if .rayScene.uploaded
        {
            .rayScene.appendStreamedCatalog(me, scene, firstPrimitive, firstMaterial)
        }
    }

    // Rebinds one dormant terrain mesh without changing any renderer table indices.
    internal mtd replaceTerrainMesh(mesh: u32, part: *Primitive)
    {
        let primitive = .meshFirst[mesh]
        let streaming = unwrap .meshStreaming
        let entry = ref streaming.meshes[streaming.byPrimitive[primitive]]
        let material = part.material < .defaultMaterial ? part.material : .defaultMaterial
        let bounds = part.bounds()
        let gpu = ref .primitives[primitive]
        deref gpu = {material: material, center: bounds.center()}
        setDeferredStreams(gpu, ref part.deferred, .materials[material].key)
        var file = Shared!{PrimitiveFile}.create(#move part.deferred)
        let data = unwrap file.getMutable()
        deref entry = {primitive: primitive, file: data, terrainFile: #move file, profileName: #move entry.profileName,
                       stage: .Dormant, levelRevision: entry.levelRevision + 1, proxyBound: entry.proxyBound}

        if .rayScene.uploaded
        {
            .rayScene.rebindStreamedMaterial(primitive, material)
        }

        if let images = .imageStreaming where primitive < images.texelScales.count
        {
            images.texelScales[primitive] = [0, 0, 0, 0]
        }
    }

    // Writes the vertex streams and the indices of primitive `index` to the GPU, and derives its
    // shader key from the streams it has. The primitive is drawn from then on.
    internal mtd writeGeometry(index: u32, geometry: GeometryView) fail
    {
        let buffers = try .createGeometry(geometry)
        .publishGeometry(index, geometry, buffers)
        .eagerMeshBytes += buffers.bytes
    }

    // Makes a complete set of vertex streams and indices drawable.
    internal mtd publishGeometry(index: u32, geometry: GeometryView, buffers: GeometryBuffers, bounds: maybe *const WorldBox = null)
    {
        let gpu = ref .primitives[index]
        .attachGeometry(gpu, geometry, buffers, ref .materials[gpu.material], bounds)
    }

    private mtd attachGeometry(gpu: *GpuPrimitive, geometry: GeometryView, buffers: GeometryBuffers, material: *const GpuMaterial, bounds: maybe *const WorldBox = null)
    {
        gpu.vertices = buffers.vertices
        gpu.extras   = buffers.extras
        gpu.indices  = buffers.indices
        setStreamLayout(gpu, material.key, geometry.extraSets, geometry.hasColors, geometry.flatNormals, withLevels: gpu.levelCount != 0)
        gpu.indexCount = cast(u32, geometry.indices.count)
        if .device is VulkanDevice
        {
            gpu.drawBounds = bounds ? deref bounds : geometry.drawBounds()
            if not material.transparent and (ShaderKey{gpu.key}).alphaMode() == .Opaque
            {
                gpu.occluder = OccluderSurface.of(geometry)
            }
        }
    }

    // Creates the buffers of the vertex streams and the indices of `geometry`; further coordinate
    // sets and colors go to a second stream, only when present. `written` counts the initial
    // data of each buffer whose creation succeeds.
    internal mtd createGeometry(geometry: GeometryView, initialize = true, written: maybe *u64 = null)->GeometryBuffers fail
    {
        var result: #returntype
        defer #fail result.release(.device)

        let streams  = geometry.streams()
        let vertices = streams[0]
        let extras   = streams[1]
        let indices  = streams[2]

        // A visibility-buffer resolve fetches the triangles it shades from storage.
        let storage     = .device.features().storageBuffers ? BufferUsage.Storage : BufferUsage.None
        let vertexUsage = BufferUsage.Vertex | storage
        result.vertices = try .createGeometryBuffer({size: Math.max(vertices.count, 4), usage: vertexUsage}, vertices, initialize)
        if written and initialize
        {
            deref written += vertices.count
        }

        result.indices = try .createGeometryBuffer({size: Math.max(indices.count, 4), usage: BufferUsage.Index | storage}, indices, initialize)
        if written and initialize
        {
            deref written += indices.count
        }

        if extras.count
        {
            result.extras = try .createGeometryBuffer({size: extras.count, usage: vertexUsage}, extras, initialize)
            if written and initialize
            {
                deref written += extras.count
            }
        }

        result.bytes = vertices.count + extras.count + indices.count
        return result
    }

    private mtd createGeometryBuffer(desc: BufferDesc, bytes: [..] const u8, initialize: bool)->BufferHandle fail
    {
        // An incremental upload publishes the geometry only after every stream is written.
        if .device is VulkanDevice as vulkan where not initialize and bytes.count == desc.size
        {
            return try vulkan.createStreamDestination(desc)
        }

        return try .device.createBuffer(desc, initialize ? bytes : [])
    }

    // Initializes the layout that early pages must match, even with no classic buffers.
    private func setDeferredStreams(gpu: *GpuPrimitive, file: *const PrimitiveFile, materialKey: u64)
    {
        let layout = file.streamLayout()
        setStreamLayout(gpu, materialKey, layout.extraSets, layout.hasColors, layout.flatNormals, withLevels: true)
    }

    // Derives the shader key and the second stream's stride from the decoded vertex streams.
    internal mtd setStreams(gpu: *GpuPrimitive, geometry: GeometryView)
    {
        setStreamLayout(gpu, .materials[gpu.material].key, geometry.extraSets, geometry.hasColors, geometry.flatNormals, withLevels: gpu.levelCount != 0)
    }

    private func setStreamLayout(gpu: *GpuPrimitive, materialKey: u64, extraSets: u32, hasColors, flatNormals, withLevels: bool)
    {
        gpu.key = materialKey | (cast(u64, extraSets) << ShaderKey.TexCoordShift)
        if hasColors
        {
            gpu.key |= ShaderKey.VertexColorBit
        }

        if flatNormals
        {
            gpu.key |= ShaderKey.FlatNormalBit
        }

        // The conventional draws can fade once their levels arrive.
        if withLevels
        {
            gpu.key |= ShaderKey.LevelFadeBit
        }

        gpu.extraStride = cast(u32, (extraSets * 2 + (hasColors ? 4 : 0)) * #sizeof(f32))
        gpu.pipelines   = Unresolved
    }
}

internal impl Renderer
{
    // Releases the GPU copy of the uploaded scene, which no frame in flight may read.
    // `keepPlaceholders` keeps the neutral textures that the next scene was prepared with.
    mtd releaseScene(keepPlaceholders = false)
    {
        .releaseVirtualTextures()
        if .device is VulkanDevice as vulkan
        {
            vulkan.drainStreamTransfers()
        }

        .decalGrid.release(.device)
        .bakedIrradianceTable.release(.device)
        .bakedLightVolume.release(.device)
        .reflectionCaptureTable.release(.device)
        .reflectionCaptureSources = {}
        .wetnessFields.release(.device)
        .wetnessLayout.clear()
        .wetnessScratch.clear()
        .wetnessReceivers = false
        .streamTrim        = .None
        .streamReserveNext = 0
        .thinShadows      = false
        .marks.clear(.device)
        .cullPrimitives.clear()
        .cullMeshes.clear()
        .cullRevision += 1
        .graph.resetHistories()
        .viewState.resetScene(.device)
        for slot in .views where slot.state
        {
            slot.state.resetScene(.device)
        }

        if .imageStreaming
        {
            .imageStreaming.invalidatePlan()
            for ref image in .imageStreaming.images
            {
                .discardImageTransfer(image)
                .releaseNormalZ(image.normalZ)
            }

            .imageStreaming.clear()
            .imageStreaming.cookGeneration = .cookGeneration
        }

        if let meshes = .meshStreaming
        {
            .rayScene.releaseReadyProxySources()
            .releaseMeshStreaming(meshes)
        }

        .imageStreaming?.localFiles.reopenAll()
        .meshStreaming?.localFiles.reopenAll()
        .streamScheduler?.files.reopenAll()
        if .packFiles
        {
            if let images = .imageStreaming
            {
                let streams: *ImageStreaming = images
                Swag.helpUntil(func|streams|()->bool => streams.loader.isIdle())
            }

            for pack in .packSources
            {
                Memory.delete(pack)
            }

            .packSources.clear()
            Memory.delete(.packFiles)
            .packFiles = null
        }

        releaseScenePrimitives(.device, .primitives.toSlice())

        for ref level in .meshLevels
        {
            .releaseLevel(level)
        }

        .meshLevels.clear()
        .eagerMeshBytes       = 0
        .meshLevelBytes       = 0
        .uploadedTextureBytes = 0
        .clusterPages.releaseAll(.device)
        .clusterCutReady.reset()
        .clusterTables.release(.device)
        .poolClusterPages = false

        for texture, index in .colorTextures
        {
            .releaseImageTexture(texture, .colorEntries[index])
        }

        for texture, index in .dataTextures
        {
            .releaseImageTexture(texture, .dataEntries[index])
        }

        for ref placeholder in .imagePlaceholders where not keepPlaceholders
        {
            .device.destroyDescriptor(placeholder.entry)
            .device.destroyTexture(placeholder.texture)
            deref placeholder = {}
        }

        releaseSceneSamplers(.device, .samplers.toSlice(), .samplerEntries.toSlice())

        .deformation.release(.device)
        .rayStructures.release(.device)
        .rayScene.release(.device)
        .primitives.clear()
        .meshFirst.clear()
        .cellMeshRefs.clear()
        .cellImageRefs.clear()
        .explicitMeshStreams.clear()
        .explicitImageStreams.clear()
        .colorTextures.clear()
        .dataTextures.clear()
        .samplers.clear()
        .colorEntries.clear()
        .dataEntries.clear()
        .samplerEntries.clear()

        // Only the default material remains: a world draws nothing it does not know.
        .animatedMaterials.clear()
        .variant = NoVariant
        .materialRevision = 0
        .materials.clear()
        .shaderMaps.clear()
        .materialTable.clear()
        .materials.add(.gpuMaterial(null, {}))
        .materialTable.add(Shading.MaterialConstants.from({}))
        .markMaterials()
    }

    // Marks record `material` of the material table as changed, in each table that exists: a table
    // created later writes every record.
    mtd markMaterial(material: u64)
    {
        for ref dirty, slot in .materialsDirty where .materialBuffers[slot].count
        {
            dirty.mark(material)
        }
    }

    // Writes material edits and the texture bindings of the active view into the material table
    // of the last frame's slot ([[Renderer.drawTableSlot]]), which the frame before does not read
    // when it may still be drawn.
    mtd uploadMaterialTable() fail
    {
        try .bakedIrradianceTable.upload(.device)
        let slot = .drawTableSlot
        if .shaderMaps.count
        {
            try .shaderMapsDirty[slot].write(.device, ref .shaderMapBuffers[slot], elementsOf(.shaderMaps.toSlice()), 1)
        }
        try .materialsDirty[slot].write(.device, ref .materialBuffers[slot], elementsOf(.materialTable.toSlice()), #sizeof(Shading.MaterialConstants) / #sizeof(Vector4))
    }

    // Returns the uploaded copy in `textures` of `image`, or the invalid handle when there is none.
    mtd const texture(textures: Array!{TextureHandle}, image: u32)->TextureHandle
    {
        return image < textures.count ? textures[image] : TextureHandle{}
    }
}

// The anisotropy of the samplers made with the renderer, and of a scene uploaded with the default settings.
internal const DefaultAnisotropy = 16.0_f32

// A trilinear and repeating sampler with the anisotropy of the settings a scene was uploaded with.
internal struct MapSampler
{
    anisotropy: f32
    handle:     SamplerHandle
    entry:      Descriptor
}

private impl Renderer
{
    // Chooses the sampler of the textures that name none, for the scene about to be uploaded. Materials keep the entry they
    // were built with, so a sampler lives as long as the renderer.
    mtd selectMapSampler() fail
    {
        let anisotropy = Math.max(.settings.textures.maxAnisotropy, 1)
        if .mapSampler.anisotropy == anisotropy
        {
            return
        }

        if anisotropy == DefaultAnisotropy
        {
            .mapSampler = {anisotropy, .defaultSampler, .defaultEntry}
            return
        }

        for sampler in .mapSamplers where sampler.anisotropy == anisotropy
        {
            .mapSampler = sampler
            return
        }

        let handle = try .device.createSampler({maxAnisotropy: anisotropy})
        defer #fail .device.destroySampler(handle)
        let entry = try .device.createSamplerDescriptor(handle)
        .mapSampler = {anisotropy, handle, entry}
        .mapSamplers.add(.mapSampler)
    }
}

private func acquireSceneSamplers(device: IDevice, source: [..] const Sampler, maxAnisotropy: f32,
                                  samplers: *Array!{SamplerHandle}, entries: *Array!{Descriptor}) fail
{
    samplers.reserve(source.count)
    entries.reserve(source.count)
    for sampler in source
    {
        let handle = try device.createSampler(samplerDesc(sampler, maxAnisotropy))
        samplers.add(handle)
        entries.add(try device.createSamplerDescriptor(handle))
    }
}

private func releaseSceneSamplers(device: IDevice, samplers: [..] const SamplerHandle, entries: [..] const Descriptor)
{
    for entry in entries
    {
        device.destroyDescriptor(entry)
    }

    for sampler in samplers
    {
        device.destroySampler(sampler)
    }
}

// Counts the texel storage of a scene texture, including the mip chain built by the device.
private func textureBytes(desc: TextureDesc)->u64
{
    var width  = desc.width
    var height = desc.height
    var levels = desc.levels
    var bytes  = 0_u64
    while width and height
    {
        bytes += desc.format.byteCount(width, height)
        if levels
        {
            levels -= 1
            if not levels
            {
                break
            }
        }
        else if not desc.mipmaps
        {
            break
        }

        if width == 1 and height == 1
        {
            break
        }

        width  = Math.max(width >> 1, 1)
        height = Math.max(height >> 1, 1)
    }

    return bytes * desc.imageCount()
}

private impl Renderer
{
    // Pipelines of a primitive before any is resolved.
    const Unresolved: [PipelineSlots] u32 = [PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                             PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                             PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                             PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                             PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                             PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                             PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                             PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                             PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                             PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                             PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing]

    // Adds `material` of `scene` to the materials and to the material table.
    mtd addMaterial(scene: *const Scene, material: Material, imageFirst: u32 = 0, samplerFirst: u32 = 0, materialFirst: u32 = 0)
    {
        var gpu = .gpuMaterial(scene, material, imageFirst, samplerFirst)
        if material.materialShader < scene.materialShaders.count
        {
            let source = scene.materialShaders[material.materialShader].source.toString()
            if source.count
            {
                gpu.materialShader = .registerMaterialShader(source)
                gpu.displaced = hasMaterialDisplacement(source)
                gpu.readsColor = Utf8.contains(source, "vertexColor")
            }
        }

        .thinShadows = .thinShadows or gpu.filtersLight
        gpu.readsColor = gpu.readsColor or material.vertexColorChannels != .None or material.terrain.layers[0] != NoMaterial
        gpu.relief     = material.parallaxDepthUv != 0 or material.terrain.layers[0] != NoMaterial
        var record = Shading.MaterialConstants.from(material)
        for entry, layer in material.terrain.layers where entry != NoMaterial
        {
            record.terrainLayers[layer] = materialFirst + entry + 1
        }

        record.terrainParameters.x = material.terrain.heightBlend
        let period = material.terrain.triplanarPeriod
        record.terrainParameters.y = period != 0 ? 1.0 / cast(f32, period) : 0
        record.terrainMacro        = material.terrain.macroVariation
        record.wetnessResponse     = Math.isFinite(material.wetnessResponse) ? Math.saturate(material.wetnessResponse) : 0
        if record.terrainLayers[0]
        {
            gpu.key &= ~ShaderKey.DielectricBit
        }

        if not gpu.transparent and not material.unlit
        {
            .wetnessReceivers = .wetnessReceivers or record.wetnessResponse > 0
            if .decalGrid.count or record.wetnessResponse > 0
            {
                gpu.key |= ShaderKey.SurfaceLayersBit
            }

            if .decalGrid.count and not material.ignoresDecals
            {
                record.attenuationColor.w = cast(f32, .decalGrid.descriptor.index)
            }
        }

        if material.shaderTextures.count
        {
            record.shaderMaps.x = cast(u32, .shaderMaps.count)
            record.shaderMaps.y = cast(u32, material.shaderTextures.count)
            for reference in material.shaderTextures
            {
                var pair: Shading.U32x4
                let local = scene.imageOf(reference)
                if local < scene.images.count and .texture(.dataTextures, imageFirst + local).isValid()
                {
                    let sampler = scene.textures[reference.texture].sampler
                    pair.x = .slotEntry(.dataEntries[imageFirst + local], TextureSlotCount, material.alphaMode)
                    pair.y = sampler < scene.samplers.count ? .samplerEntries[samplerFirst + sampler].index : .mapSampler.entry.index
                }
                .shaderMaps.add(pair)
            }

            for ref dirty in .shaderMapsDirty
            {
                dirty.markAll()
            }
        }

        record.maps = gpu.maps
        .materials.add(gpu)
        .materialTable.add(record)
        .markMaterials()
    }

    // Marks every record of the material table as changed.
    mtd markMaterials()
    {
        for ref dirty in .materialsDirty
        {
            dirty.markAll()
        }
    }

    // Returns the draw table of the last frame, which the next frame writes too unless the last
    // frame may still be drawn.
    internal mtd drawTable()->*DrawTable => ref .drawTables[.drawTableSlot]

    // Builds and writes one primitive at a time while the active scene owns
    // its original GPU resources. Material classification needs no new image bindings.
    mtd prepareSceneGeometry(scene: *const Scene, animated: [..] const AnimatedMaterial, uses: [..] const ImageUsage)->SceneGeometry fail
    {
        var materials: Array!{GpuMaterial}
        materials.reserve(scene.materials.count + 1)
        for material in scene.materials
        {
            materials.add(.gpuMaterial(null, material))
        }

        let defaultMaterial = cast(u32, materials.count)
        materials.add(.gpuMaterial(null, {}))
        for ref item in animated
        {
            materials[item.index] = .gpuMaterial(null, item.reach)
        }

        // Image demand and eager cooks use the same per-primitive UV densities.
        var shareScales = false
        for file, index in scene.imageFiles where not file.path.isEmpty() and (uses[index].color or uses[index].data)
        {
            shareScales = true
            break
        }

        // Bounds, densities, cook keys and lookups read the whole geometry and share nothing. The vertex streams of a primitive only
        // live while it is prepared, unless its cook takes them: a scene never holds them all beside its own geometry.
        var preparing: Array!{PreparedPrimitive}
        for ref mesh in scene.meshes
        {
            for ref primitive in mesh.primitives
            {
                preparing.add({mesh: mesh, primitive: primitive})
            }
        }

        let prepared = preparing.toSlice()
        defer #fail
        {
            for ref item in prepared
            {
                Memory.delete(item.eager.eager)
            }
        }

        let table = materials.toSlice()
        parallel for |self = me, prepared, table, defaultMaterial, shareScales| number in prepared.count
        {
            let item      = ref prepared[number]
            let primitive = unwrap item.primitive
            item.bounds = primitive.bounds()
            if shareScales
            {
                item.scales = coordinateScales(primitive)
            }

            if primitive.deferred.isEmpty()
            {
                let material = primitive.material < defaultMaterial ? primitive.material : defaultMaterial
                let gpu      = GpuPrimitive{material: material, center: item.bounds.center()}
                var streams  = GeometryStreams.build(primitive)
                item.eager = self.prepareEagerMesh(unwrap item.mesh, primitive, gpu, cast(u32, number), table, ref streams,
                                                   shareScales ? ref item.scales : null)
                let source = item.eager.eager ? ref item.eager.eager.streams : ref streams
                item.layout = {source.extraSets, source.hasColors, source.flatNormals}
            }
        }

        var result: #returntype
        defer #fail .releasePreparedSceneGeometry(ref result)
        result.meshBoxes.reserve(scene.meshes.count)
        result.meshFirst.reserve(scene.meshes.count + 1)
        var placements: Array!{u64}
        for mesh, meshIndex in scene.meshes
        {
            var box: Bounds
            result.meshFirst.add(cast(u32, result.primitives.count))
            for primitive in mesh.primitives
            {
                let index    = cast(u32, result.primitives.count)
                let material = primitive.material < defaultMaterial ? primitive.material : defaultMaterial
                let item     = ref prepared[index]
                let bounds   = item.bounds
                box.add(bounds)
                result.primitives.add({material: material, center: bounds.center()})
                let gpu = result.primitives.backPtr()
                if shareScales
                {
                    result.texelScales.add(item.scales)
                }

                if not primitive.deferred.isEmpty()
                {
                    setDeferredStreams(gpu, ref primitive.deferred, materials[material].key)
                    continue
                }

                if item.eager.eagerIndices
                {
                    // A decoded source is not a resident level. Publish its
                    // base through the same queue as a file-backed mesh.
                    setStreamLayout(gpu, materials[material].key, item.layout.extraSets, item.layout.hasColors, item.layout.flatNormals, withLevels: true)
                    if placements.isEmpty()
                    {
                        // Count each node's instances without reading its transforms.
                        placements.resize(scene.meshes.count)
                        for node in scene.nodes where node.mesh < placements.count
                        {
                            placements[node.mesh] += node.placementCount()
                        }
                    }

                    item.eager.eagerPlacements = placements[meshIndex]
                    result.eagerMeshes.add(#move item.eager)
                    item.eager = {}
                    continue
                }

                let streams = GeometryStreams.build(primitive)
                let view    = streams.view(primitive.indices.toSlice())
                let buffers = try .createGeometry(view)
                .attachGeometry(gpu, view, buffers, ref materials[material])
                result.bytes += buffers.bytes
            }

            result.meshBoxes.add(box)
        }

        result.meshFirst.add(cast(u32, result.primitives.count))
        return result
    }

    mtd releasePreparedSceneGeometry(geometry: *SceneGeometry)
    {
        for ref mesh in geometry.eagerMeshes
        {
            Memory.delete(mesh.eager)
        }

        if geometry.primitives.count
        {
            releaseScenePrimitives(.device, geometry.primitives.toSlice())
            .finishRejectedSceneUploads()
        }
    }

    // Retires implicit Vulkan uploads even if the caller continues to use the
    // active scene without submitting another frame.
    mtd finishRejectedSceneUploads()
    {
        if .device is VulkanDevice
        {
            catch
            {
                let ticket = try .device.submit({lists: []})
                try .device.wait(ticket)
            }
        }
    }

    // Acquires new authored images and sampling state without changing the active scene.
    mtd prepareSceneBindings(scene: *const Scene, uses: [..] const ImageUsage, features: DeviceFeatures, sharedScene: Shared!{Scene})->SceneBindings fail
    {
        var result: #returntype
        defer #fail
        {
            for source in result.decodedImages
            {
                Memory.delete(source)
            }
            for texture, index in result.colorTextures
            {
                .releaseImageTexture(texture, result.colorEntries[index])
            }

            for texture, index in result.dataTextures
            {
                .releaseImageTexture(texture, result.dataEntries[index])
            }

            releaseSceneSamplers(.device, result.samplers.toSlice(), result.samplerEntries.toSlice())
            .finishRejectedSceneUploads()
        }

        try .selectMapSampler()
        try acquireSceneSamplers(.device, scene.samplers.toSlice(), .mapSampler.anisotropy, ref result.samplers, ref result.samplerEntries)

        result.colorTextures.resize(scene.images.count)
        result.dataTextures.resize(scene.images.count)
        result.colorEntries.resize(scene.images.count)
        result.dataEntries.resize(scene.images.count)
        result.decodedImages.resize(scene.images.count)
        for image, index in scene.images where (uses[index].color or uses[index].data) and image.width > 0
        {
            // A file-backed image is replaced by the streaming placeholder below.
            if index < scene.imageFiles.count and not scene.imageFiles[index].path.isEmpty()
            {
                continue
            }

            // Authored levels go up as they are where the device samples them. A color
            // read needs the sRGB variant the decoded image goes up as, which BC4, BC5 and BC6H
            // lack. BC4 reads as red alone, where its decoded image is gray: only red reads take
            // its blocks.
            if index < scene.compressedImages.count
            {
                let compressed = ref scene.compressedImages[index]
                let srgb       = compressed.format.srgbVariant() != compressed.format
                if compressed.levels and
                   features.samplesFormat(compressed.format) and
                   (srgb or not uses[index].color) and
                   (compressed.format != .Bc4 or not uses[index].nonRed)
                {
                    let blocks = compressed.blocks.toSlice()
                    var desc   = TextureDesc{width: compressed.width, height: compressed.height, format: compressed.format,
                                             levels: compressed.levels, mipmaps: compressed.format.isCompressed()}
                    if uses[index].color
                    {
                        desc.format                 = compressed.format.srgbVariant()
                        result.colorTextures[index] = try me.createAuthoredTexture(desc, image, blocks)
                        result.textureBytes         += textureBytes(desc)
                        result.colorEntries[index]  = try .device.createTextureDescriptor(result.colorTextures[index])
                    }

                    if uses[index].data
                    {
                        desc.format                = compressed.format
                        result.dataTextures[index] = try me.createAuthoredTexture(desc, image, blocks)
                        result.textureBytes        += textureBytes(desc)
                        result.dataEntries[index]  = try .device.createTextureDescriptor(result.dataTextures[index])
                    }

                    continue
                }
            }

            let cutoffs = uses[index].cookMaskCutoffs()
            let authoredLevels = index < scene.compressedImages.count and scene.compressedImages[index].levels != 0
            let cookMipmaps = .cooking.textures and .cooking.onDemand
            let maskCook = not cutoffs.isEmpty() and not authoredLevels and cookMipmaps
            // Compile-time execution has no worker threads, so it cannot enqueue
            // this cook without running it on the caller.
            if Swag.jit()
            {
                fail Errors.UnsupportedFormatError{"asynchronous image preparation is unavailable during compile-time execution"}
            }
            let source = Memory.new!{DecodedImageCook}()
            defer #fail Memory.delete(source)
            source.cutoffs = maskCook ? cutoffs : MaskCutoffs{}
            source.cook    = cookMipmaps
            source.color   = uses[index].color
            source.data    = uses[index].data
            if sharedScene.hasValue()
            {
                source.scene = sharedScene
                source.index = cast(u32, index)
            }
            else
            {
                source.memory = Cook.reserveProcessCookMemory(Math.max(image.pixels.count, 1), .assetDecodeBudget, .Textures)
                if not source.memory.hasValue()
                {
                    fail Cook.MemoryBudgetError{"the decoded image snapshot exceeds the available cook memory"}
                }
                source.memory.getMutable()!.setIdle(true)
                source.image = image
            }
            result.decodedImages[index] = source
            result.needsPlaceholders    = true
        }

        // Create them while the active scene is still there: a device that refuses one refuses the upload.
        if result.needsPlaceholders
        {
            for kind in TexturePlaceholder
            {
                discard try .imagePlaceholder(kind)
            }
        }

        return result
    }

    // The device accepts a complete block chain in one upload. For authored texels, level zero
    // is in the decoded image and the remaining levels are written explicitly.
    mtd createAuthoredTexture(desc: TextureDesc, image: *const Pixel.Image, levels: [..] const u8)->TextureHandle fail
    {
        if desc.format.isCompressed()
        {
            return try .createMaterialTexture(desc, levels)
        }

        var base = image.convertedSamplesTo(.RGBA8)
        base.flip()
        let texture = try .createMaterialTexture(desc, base.pixels.toSlice())
        defer #fail .device.destroyTexture(texture)
        var offset = 0_u64
        for level in 1 until desc.levels
        {
            let size = desc.format.byteCount(Math.max(desc.width >> level, 1), Math.max(desc.height >> level, 1))
            if size > levels.count - offset
            {
                fail Errors.BadParameterError{"the authored texture mip chain is truncated"}
            }

            try .device.writeTexture({texture, level}, levels[offset until offset + size])
            offset += size
        }

        return texture
    }

    internal mtd createMaterialTexture(desc: TextureDesc, pixels: [..] const u8)->TextureHandle fail
    {
        if .device is VulkanDevice as vk
        {
            return try vk.createDeviceTexture(desc, pixels, concurrentRead: true)
        }

        return try .device.createTexture(desc, pixels)
    }

    // Writes the records of the instance slots of `world` that changed into the draw table of the
    // last frame ([[Renderer.drawTable]]).
    internal mtd uploadDrawTable(world: *const RenderWorld, culling = false, profiler: maybe *FrameProfiler = null, parent: ProfileJob = {}, clusters = false) fail
        => try .drawTable().upload(.device, world, culling, profiler, parent, clusters)

    // Returns what the passes read for `material`.
    mtd const gpuMaterial(scene: maybe *const Scene, material: Material, imageFirst: u32 = 0, samplerFirst: u32 = 0)->GpuMaterial
    {
        var result: #returntype
        var mask = 0_u32
        if scene
        {
            for reference, slot in material.textures
            {
                let local = scene.imageOf(reference)
                if local >= scene.images.count
                {
                    continue
                }

                let image   = imageFirst + local
                let color   = isColorSlot(slot)
                let texture = .texture(color ? .colorTextures : .dataTextures, image)
                if not texture.isValid()
                {
                    continue
                }

                // Only the textures that were uploaded are read: the shader key lists them.
                mask |= 1 << cast(u32, slot)
                result.maps[slot].x = .slotEntry(color ? .colorEntries[image] : .dataEntries[image], slot, material.alphaMode)
                result.maps[slot].y = .mapSampler.entry.index
                let sampler = scene.textures[reference.texture].sampler
                if sampler < scene.samplers.count
                {
                    result.maps[slot].y = .samplerEntries[samplerFirst + sampler].index
                }
            }
        }

        result.key             = ShaderKey.ofMaterial(material, mask)
        result.transparent     = material.alphaMode == .Blend or (not material.unlit and material.transmission > 0)
        result.filtersLight    = filtersLight(ref material)
        result.frontFaceShadow = material.frontFaceShadow and not material.doubleSided
        result.castsNoShadow   = castsNoShadow(ref material)
        return result
    }
}

private func releaseScenePrimitives(device: IDevice, primitives: [..] GpuPrimitive)
{
    for ref primitive in primitives
    {
        primitive.visibility.release(device)
        device.destroyBuffer(primitive.vertices)
        device.destroyBuffer(primitive.extras)
        device.destroyBuffer(primitive.indices)
    }
}

// Reports whether texture slot `slot` holds sRGB color, read through an sRGB texture.
internal func isColorSlot(slot: u64)->bool
{
    const ColorSlots = (1_u64 << cast(u64, TextureSlot.BaseColor)) |
                       (1_u64 << cast(u64, TextureSlot.Emissive)) |
                       (1_u64 << cast(u64, TextureSlot.SheenColor)) |
                       (1_u64 << cast(u64, TextureSlot.SpecularColor)) |
                       (1_u64 << cast(u64, TextureSlot.DiffuseTransmissionColor)) |
                       (1_u64 << cast(u64, TextureSlot.Reflection)) |
                       (1_u64 << cast(u64, TextureSlot.ShaderColor0)) |
                       (1_u64 << cast(u64, TextureSlot.ShaderColor1)) |
                       (1_u64 << cast(u64, TextureSlot.ShaderColor2)) |
                       (1_u64 << cast(u64, TextureSlot.ShaderColor3))
    return slot < TextureSlotCount and (ColorSlots & (1_u64 << slot)) != 0
}

private enum MaterialMaskAlpha
{
    Fixed
    Animated
    Spatial
}

// An animated uniform threshold still tests a single alpha image at any instant.
// Vertex alpha and decals can vary the test across the surface in the same frame.
private func materialMaskAlpha(scene: *const Scene)->Array!{MaterialMaskAlpha}
{
    var result: #returntype
    result.resize(scene.materials.count)
    var hasMask = false
    for ref material in scene.materials where material.alphaMode == .Mask and material.texture(.BaseColor).isPresent()
    {
        hasMask = true
        break
    }

    if not hasMask
    {
        return result
    }

    for clip in scene.animations
    {
        for channel in clip.channels where channel.target < result.count and (channel.path == .BaseColor or channel.path == .AlphaCutoff)
        {
            result[channel.target] = .Animated
        }
    }

    for mesh in scene.meshes
    {
        for ref primitive in mesh.primitives
        {
            let colors = primitive.deferred.isEmpty() ? not primitive.colors.isEmpty() : primitive.deferred.streamLayout().hasColors
            if not colors
            {
                continue
            }

            let index = primitive.material
            if index < result.count and (scene.materials[index].vertexColorChannels & .Alpha) != .None
            {
                result[index] = .Spatial
            }

            for variant in primitive.variants where variant.material < result.count and (scene.materials[variant.material].vertexColorChannels & .Alpha) != .None
            {
                result[variant.material] = .Spatial
            }
        }
    }

    for decal in scene.decals where decal.material < result.count
    {
        result[decal.material] = .Spatial
    }

    return result
}

// Gives the first RGBA8 alpha code that passes the shader's cutoff and base factor.
private func alphaCutoffCode(material: *const Material)->u32
{
    let cutoff = material.alphaCutoff
    let factor = material.baseColor.w
    if not Math.isFinite(cutoff) or not Math.isFinite(factor) or cutoff <= 0 or cutoff > factor
    {
        return 0
    }

    var code = cast(u32, Math.clamp(Math.ceil(255 * (cutoff / factor)), 1, 255))
    if code > 1 and (cast(f32, code - 1) / 255) * factor >= cutoff
    {
        code -= 1
    }
    else if code < 255 and (cast(f32, code) / 255) * factor < cutoff
    {
        code += 1
    }

    return code
}

// Records the channels and interpretation each material needs from its images.
private func imageUsage(scene: *const Scene)->Array!{ImageUsage}
{
    var result: #returntype
    result.resize(scene.images.count)
    let maskAlpha = materialMaskAlpha(scene)
    for ref material, index in scene.materials
    {
        for reference in material.shaderTextures
        {
            let image = scene.imageOf(reference)
            if image < scene.images.count
            {
                result[image].data = true
                result[image].nonRed = true
                result[image].nonNormal = true
            }
        }

        for reference, slot in material.textures
        {
            let image = scene.imageOf(reference)
            if image >= scene.images.count
            {
                continue
            }

            let usage = ref result[image]
            usage.nonRed = usage.nonRed or not isRedSlot(slot)
            if isColorSlot(slot)
            {
                usage.color = true
                let baseColor = slot == cast(u64, TextureSlot.BaseColor)
                usage.alpha = usage.alpha or (baseColor and material.alphaMode != .Opaque) or
                              slot >= Shading.FirstShaderTexture
                let mask = baseColor and material.alphaMode == .Mask and maskAlpha[index] != .Spatial and not material.texture(.Opacity).isPresent()
                usage.noteMask(mask ? alphaCutoffCode(material) : 0, animated: mask and maskAlpha[index] == .Animated)
                if mask
                {
                    let sampler = scene.samplerOf(reference)
                    usage.linearMask = usage.linearMask or (sampler.minFilter == .Linear and sampler.mipmapFilter != .None)
                    usage.pointMipBlendMask = usage.pointMipBlendMask or (sampler.minFilter == .Nearest and sampler.mipmapFilter == .Linear)
                }
            }
            else
            {
                usage.data      = true
                usage.nonNormal = usage.nonNormal or not isNormalSlot(slot)
            }
        }
    }

    for ref binding in scene.bakedIrradiance
    {
        let image = scene.imageOf(binding.map)
        if image < scene.images.count
        {
            result[image].color      = true
            result[image].nonRed     = true
            result[image].varyingMask = true
        }

        let direction = scene.imageOf({texture: binding.direction.texture})
        if direction < scene.images.count
        {
            result[direction].data      = true
            result[direction].nonRed    = true
            result[direction].nonNormal = true
        }
    }

    for ref shadow in scene.bakedShadowMaps
    {
        let image = scene.imageOf({texture: shadow.texture})
        if image < scene.images.count
        {
            result[image].data      = true
            result[image].nonRed    = true
            result[image].nonNormal = true
        }
    }

    return result
}

// Reports whether a material slot reads a tangent-space normal.
internal func isNormalSlot(slot: u64)->bool
{
    return slot == cast(u64, TextureSlot.Normal) or slot == cast(u64, TextureSlot.ClearcoatNormal)
}

// Reports whether a material slot reads only the red channel of its texture.
private func isRedSlot(slot: u64)->bool
{
    const RedSlots = (1_u64 << cast(u64, TextureSlot.Occlusion)) |
                     (1_u64 << cast(u64, TextureSlot.Clearcoat)) |
                     (1_u64 << cast(u64, TextureSlot.Transmission)) |
                     (1_u64 << cast(u64, TextureSlot.Iridescence)) |
                     (1_u64 << cast(u64, TextureSlot.Opacity))
    return (RedSlots & (1_u64 << slot)) != 0
}

// Returns the device sampler state of a glTF sampler.
//
// Trilinear sampling also filters anisotropically, up to what the device supports: glTF leaves
// anisotropy to the viewer, and every reference viewer enables it.
internal func samplerDesc(sampler: Sampler, maxAnisotropy: f32 = DefaultAnisotropy)->SamplerDesc
{
    func address(wrap: TextureWrap)->AddressMode
    {
        switch wrap
        {
        case .Repeat:         return .Repeat
        case .ClampToEdge:    return .ClampToEdge
        case .MirroredRepeat: return .MirroredRepeat
        }
    }

    func filter(value: TextureFilter)->FilterMode => value == .Nearest ? .Nearest : .Linear

    var result = SamplerDesc{addressU: address(sampler.wrapS),
                             addressV: address(sampler.wrapT),
                             magFilter: filter(sampler.magFilter),
                             minFilter: filter(sampler.minFilter)}
    switch sampler.mipmapFilter
    {
    case .None:    result.mipFilter = .None
    case .Nearest: result.mipFilter = .Nearest
    case .Linear:  result.mipFilter = .Linear
    }

    if result.minFilter == .Linear and result.mipFilter == .Linear
    {
        result.maxAnisotropy = maxAnisotropy
    }

    return result
}

// Interleaves the coordinate sets after the first and the colors of `primitive` into the second
// vertex stream. Returns the stream, the number of further sets, and whether it holds colors.
internal func buildExtras(primitive: *const Primitive)->(Array!{f32}, u32, bool)
{
    let count = primitive.positions.count
    var sets  = 0_u32
    while sets < 3 and primitive.texCoords(sets + 1).count == count
    {
        sets += 1
    }

    let colors = primitive.colors.count == count
    var result: Array!{f32}
    if not sets and not colors
    {
        return (result, 0, false)
    }

    result.reserve(count * (sets * 2 + (colors ? 4 : 0)))
    for index in count
    {
        for set in sets
        {
            let texCoord = primitive.texCoords(set + 1)[index]
            result.add(texCoord.x)
            result.add(texCoord.y)
        }

        if colors
        {
            let color = primitive.colors[index]
            result.add(color.x)
            result.add(color.y)
            result.add(color.z)
            result.add(color.w)
        }
    }

    return (result, sets, colors)
}

// Interleaves the attributes of `primitive`, computing the normals it lacks. A primitive without
// normals is shaded flat ([[ShaderKey.FlatNormalBit]]). Tangents come from the scene, where
// [[Prism.Primitive.generateTangents]] makes the missing ones; without them the tangent is zero,
// which the shaders read as no tangent frame.
internal func buildVertices(primitive: *const Primitive)->Array!{Vertex}
{
    let count     = primitive.positions.count
    let texCoords = primitive.texCoords()
    var result: #returntype
    result.resize(count)
    for ref vertex, index in result
    {
        vertex.position = primitive.positions[index]
        if index < primitive.normals.count
        {
            vertex.normal = primitive.normals[index]
        }

        if index < texCoords.count
        {
            vertex.texCoord = texCoords[index]
        }

        if index < primitive.tangents.count
        {
            vertex.tangent = primitive.tangents[index]
        }
    }

    if primitive.normals.count != count
    {
        computeNormals(ref result, primitive.indices)
    }

    return result
}

// Gives each vertex the area-weighted sum of the face normals around it.
private func computeNormals(vertices: *Array!{Vertex}, indices: Array!{u32})
{
    for triangle in indices.count / 3
    {
        let a      = indices[triangle * 3]
        let b      = indices[triangle * 3 + 1]
        let c      = indices[triangle * 3 + 2]
        let normal = (vertices[b].position - vertices[a].position).cross(vertices[c].position - vertices[a].position)
        vertices[a].normal += normal
        vertices[b].normal += normal
        vertices[c].normal += normal
    }

    for ref vertex in deref vertices
    {
        let length = vertex.normal.length()
        vertex.normal = length > 0 ? vertex.normal * (1 / length) : Vector3{0, 1, 0}
    }
}
