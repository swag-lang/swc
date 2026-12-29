#global internal

using Core, Core.Math

private const SceneWidth  = ScreenScene.Width
private const SceneHeight = ScreenScene.Height

// The ambient occlusion and the shadow of a sun traced through a scene, in software and with ray queries.
#test
{
    for kind in 4_u32
    {
        let device = TracedTrial.open(kind & 1 != 0)
        defer CpuDevice.close(device)
        var trial        = TracedTrial.create(device, kind >= 2 ? .Lit : .None)
        let gpu: IDevice = device
        for scale in 1 to 2_u32 where scale == 1 or kind < 2
        {
            let scene   = ScreenScene.create(scale == 2)
            let view    = trial.buffer([scene.view])
            let depth   = trial.texture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
            let normals = trial.texture(SceneWidth, SceneHeight, .Rgba32Float, scene.normals.toSlice())
            let width   = SceneWidth / scale
            let height  = SceneHeight / scale
            let size    = width | (height << 16)

            let open      = trial.run!{Shading.TracedOcclusionPush}(ScreenSpaceLighting.tracedOcclusionShaders(gpu), {scene: trial.trace, view: view, depth: depth, normals: normals, radius: 1.5, size: size, falloff: 0.6, rays: 2 | (scale << 8)}, func(push: *Shading.TracedOcclusionPush, image: u32)
            {
                push.destination = image
            }, width, height)
            requireBoth(open.toSlice())

            let toward = Shading.normalize([0.6, 1, 0.4])
            let lit    = trial.run!{Shading.TracedShadowPush}(ScreenSpaceLighting.tracedShadowShaders(gpu), {scene: trial.trace, view: view, depth: depth, normals: normals, size: size, rays: 3 | (scale << 8), reach: 40, toward: [toward.x, toward.y, toward.z, scale == 1 ? 0.05_f32 : 0]}, func(push: *Shading.TracedShadowPush, image: u32)
            {
                push.destination = image
            }, width, height)
            requireBoth(lit.toSlice())
        }
    }
}

// The shadow that a scene without glass, then one whose surfaces all stop the rays, traces is the one of the widest shader.
#test
{
    for kind in 6_u32
    {
        const Layers: [3] TracedLayers   = [.None, .Cutouts, .Opaque]
        const Wanted: [3] TraceMaterials = [.Panes, .Cutout, .Plain]
        let device = TracedTrial.open(kind & 1 != 0)
        defer CpuDevice.close(device)
        var trial        = TracedTrial.create(device, Layers[kind / 2])
        let gpu: IDevice = device
        let materials    = trial.renderer.rayScene.traceMaterials
        Swag.require(materials == Wanted[kind / 2])

        let scene   = ScreenScene.create(false)
        let view    = trial.buffer([scene.view])
        let depth   = trial.texture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
        let normals = trial.texture(SceneWidth, SceneHeight, .Rgba32Float, scene.normals.toSlice())
        let toward  = Shading.normalize([0.6, 1, 0.4])
        let push    = Shading.TracedShadowPush{scene: trial.trace, view: view, depth: depth, normals: normals, size: SceneWidth | (SceneHeight << 16), rays: 3 | (1 << 8), reach: 40, toward: [toward.x, toward.y, toward.z, 0.05]}
        let stage   = ScreenSpaceLighting.tracedShadowStage(gpu, materials)
        let place   = func(push: *Shading.TracedShadowPush, image: u32) { push.destination = image }
        let exact   = trial.run!{Shading.TracedShadowPush}(stage.sources(), push, place, SceneWidth, SceneHeight)
        let widest  = trial.run!{Shading.TracedShadowPush}(ScreenSpaceLighting.tracedShadowShaders(gpu), push, place, SceneWidth, SceneHeight)
        requireBoth(exact.toSlice())
        Swag.require(exact.toSlice() == widest.toSlice())
    }
}

// The rays of the reflections that go to the scene, with the lights, the emitters and the probes at their hits. In a
// scene without glass, the shader without panes gives what the widest one does. Constant opaque materials also
// give the same rays and radiance through the factor stage in darkness and studio light. A scene with
// diffuse sheets and mesh emitters keeps the emitter contribution even when its materials need no maps.
#test
{
    for kind in 14_u32
    {
        let hasProbes = kind >= 2
        let hasCache  = kind == 4 or kind == 5
        let hasPanes  = kind < 6
        let factors   = kind >= 8
        let studio    = kind == 10 or kind == 11
        let emitters  = kind >= 12
        let device    = TracedTrial.open(kind & 1 != 0)
        defer CpuDevice.close(device)
        let traced = TracedTrial.create(device, factors ? .Opaque : (hasPanes ? .None : .Cutouts), materialFactors: factors,
                                        studio: studio, emitters: emitters, sheets: emitters)
        if emitters
        {
            let rays = ref traced.renderer.rayScene
            Swag.require(GlobalIllumination.emitterFactorTrace(rays) and rays.factorSheetMaterials != 0)
            Swag.require(traced.renderer.tracedReflections.traceKind == .EmitterFactors)
        }
        else if factors
        {
            let rays = ref traced.renderer.rayScene
            Swag.require(rays.frame.environment.x == (studio ? 1 : 0) and GlobalIllumination.factorTrace(rays))
        }
        else
        {
            let counts = traced.renderer.rayScene.frame.counts
            Swag.require(counts[0] != 0 and counts[3] & Shading.FrameEmittersLit != 0)
        }
        let scene  = ScreenScene.create(kind == 2)
        var probes = ProbeScene.create(false, isCentered: true)
        let views:      [1] Shading.ScreenView = [scene.view]
        let parameters: [1] Shading.ReflectionParameters = [{raySize: [SceneWidth, SceneHeight], scale: 1, samples: 8, maxRoughness: 1, screenRoughness: -1, distance: 30}]
        var random:     Random.Generator
        random.seedU32(31337)
        var cells:      Array!{u32}
        var rays:       Array!{Shading.F32x4}

        // Compact indices after the indirect header, with the original directions in the ray image.
        cells.resize(Shading.ReflectionMissOffset)
        rays.resize(SceneWidth * SceneHeight)
        for depth, i in scene.depth where depth < 1
        {
            let n = scene.normals[i]
            let d = Shading.normalize(Shading.probeDecode([n.x * 2 - 1, n.y * 2 - 1]) + cast(Shading.F32x3, [random.nextF32(-0.7, 0.7), random.nextF32(-0.7, 0.7), random.nextF32(-0.7, 0.7)]))
            cells.add(cast(u32, i))
            rays[i] = [d.x, d.y, d.z, 0]
        }

        let count = cast(u32, cells.count - Shading.ReflectionMissOffset)
        cells[3] = count
        probes.constant.params[2] = hasCache ? 1.0_f32 : 1.5_f32
        let constants: [1] Shading.ProbeConstants = [probes.constant]
        var trial:     StageTrial
        trial.device    = device
        trial.add(views)
        trial.add(parameters)
        trial.add(cells.toSlice())
        trial.add(constants)
        trial.add(probes.data.toSlice())
        trial.addEmpty(4096 * 32)
        trial.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
        trial.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.normals.toSlice())
        probes.addAtlases(ref trial, ref random)
        let rayBytes = Swag.makeSlice(cast([*] const u8, rays.toSlice().buffer), rays.count * #sizeof(Shading.F32x4))
        trial.addImage(SceneWidth, SceneHeight, .Rgba32Float, rayBytes)
        trial.addImage(SceneWidth, SceneHeight, .Rgba16Float)
        for table, i in [8_u32, 9, 12, 4]
        {
            trial.links.add({3, cast(u32, ProbeScene.Atlases + i), table})
        }

        // Several groups can write the same cell of the cache, in any order.
        let push = Shading.ReflectionTracePush{scene: traced.trace, probeVolume: hasProbes ? 1 : 0, cache: hasCache ? 0 : 0xFFFFFFFF}
        let place = func(push: *Shading.ReflectionTracePush, tables: [..] const u32)
        {
            push.view        = tables[0]
            push.parameters  = tables[1]
            push.misses      = tables[2]
            push.probeVolume = push.probeVolume != 0 ? tables[3] : 0
            push.cache       = push.cache == 0 ? tables[5] : push.cache
            push.depth       = tables[6]
            push.normals     = tables[7]
            push.rays        = tables[10]
            push.radiance    = tables[11]
        }

        trial.run!{Shading.ReflectionTracePush}(TracedReflections.traceShaders(kind & 1 != 0), push, place, [(count + 63) / 64, 1, 1])
        if not hasPanes
        {
            let materials = traced.renderer.rayScene.traceMaterials
            let made      = trial.results.count
            let stage     = TracedReflections.traceStage(kind & 1 != 0, materials, factors: factors and not emitters, emitterFactors: emitters)
            Swag.require(materials == (factors ? TraceMaterials.Plain : TraceMaterials.Cutout))
            trial.run!{Shading.ReflectionTracePush}(stage.sources(), push, place, [(count + 63) / 64, 1, 1])
            Swag.require(trial.results[6].toSlice() == trial.results[made + 6].toSlice())
            // Separate shaders can round the same radiance to adjacent half floats.
            let general     = cast([*] const Shading.F32x4, trial.results[7].toSlice().buffer)
            let specialized = cast([*] const Shading.F32x4, trial.results[made + 7].toSlice().buffer)
            for pixel in SceneWidth * SceneHeight
            {
                Swag.require(general[pixel].w == specialized[pixel].w)
                for channel in 3 where general[pixel][channel] != specialized[pixel][channel]
                {
                    let a = cast(s32, Gpu.CpuTexel.floatToHalf(general[pixel][channel]))
                    let b = cast(s32, Gpu.CpuTexel.floatToHalf(specialized[pixel][channel]))
                    Swag.require(Math.abs(a - b) <= 1,
                                 Format.toString("case %, pixel %, channel %: half-float values % and %", kind, pixel, channel, a, b))
                }
            }
        }

        var hits, misses, skips, lit, learned: u32
        for ray in Swag.makeSlice(cast([*] const Shading.F32x4, trial.results[6].toSlice().buffer), SceneWidth * SceneHeight)
        {
            hits   += ray.w == 1 ? 1 : 0
            misses += ray.w == 0 and Swag.vecAny(ray.xyz != 0) ? 1 : 0
            skips  += ray.w == -2 ? 1 : 0
        }

        for light in Swag.makeSlice(cast([*] const Shading.F32x4, trial.results[7].toSlice().buffer), SceneWidth * SceneHeight)
        {
            lit += light.x > 0.01 ? 1 : 0
        }

        for entry, i in Swag.makeSlice(cast([*] const Shading.U32x4, trial.results[5].toSlice().buffer), 8192) where i % 2 == 0
        {
            learned += entry.w != 0 ? 1 : 0
        }

        Swag.require(hits > 60 and misses > 20 and lit > 50 and (learned > 10) == hasCache,
                     Format.toString("% hits, % misses, % without a ray, % with light, % cells of the cache", hits, misses, skips, lit, learned))
    }
}

// What the glass of the camera reflects: panes, layers, lamps, and the probes at its hits.
#test
{
    for kind in 5_u32
    {
        const Width  = 96_u32
        const Height = 72_u32
        let hasProbes = kind & 2 != 0
        let isDeep    = kind == 4
        let device    = TracedTrial.open(kind & 1 != 0)
        defer CpuDevice.close(device)
        var traced                            = TracedTrial.create(device, isDeep ? .Deep : .Films)
        let scene                             = ScreenScene.create(true)
        let probes                            = ProbeScene.create(false, isCentered: true)
        let views:     [1] Shading.ScreenView = [scene.view]
        let constants: [1] Shading.ProbeConstants     = [probes.constant]
        var random:    Random.Generator
        var trial:     StageTrial
        trial.device    = device
        trial.add(views)
        trial.add(constants)
        trial.add(probes.data.toSlice())
        probes.addAtlases(ref trial, ref random)
        trial.addImage(Width, Height, .Rgba16Float)
        trial.addImage(Width, Height, .Rgba32Float)
        for table, i in [3_u32, 4, 7, 2]
        {
            trial.links.add({1, cast(u32, ProbeScene.Atlases + i), table})
        }

        let gpu:   IDevice = device
        let rays = ref traced.renderer.rayScene
        var lamps: GlassReflectionLights
        let tree = expect lamps.prepare(gpu, rays.punctual.toSlice()[rays.punctualCounts[1] until rays.punctual.count])
        Swag.require(tree != 0)
        let push = Shading.GlassTracePush{scene: traced.trace, reach: 30, maxRoughness: 0.3, high: Width | (Height << 16), size: [Width, Height], probeVolume: hasProbes ? 1 : 0, lamps: tree, frame: 3 + kind}
        trial.run!{Shading.GlassTracePush}(TracedReflections.glassShaders(kind & 1 != 0), push, func(push: *Shading.GlassTracePush, tables: [..] const u32)
        {
            push.view        = tables[0]
            push.probeVolume = push.probeVolume != 0 ? tables[1] : 0
            push.destination = tables[5]
            push.motion      = tables[6]
        }, [Width / 8, Height / 8, 1])

        // Mirrors have a positive depth, and wide lobes a negative one with a motion.
        var mirrors, lobes, moving: u32
        for light in Swag.makeSlice(cast([*] const Shading.F32x4, trial.results[3].toSlice().buffer), Width * Height)
        {
            mirrors += light.w > 0 ? 1 : 0
            lobes   += light.w < 0 ? 1 : 0
        }

        for motion in Swag.makeSlice(cast([*] const Shading.F32x4, trial.results[4].toSlice().buffer), Width * Height)
        {
            moving += motion.w != 0 ? 1 : 0
        }

        Swag.require(mirrors > 100 and lobes > 100 and moving > 50, Format.toString("% mirrors, % wide lobes, % with a motion", mirrors, lobes, moving))
    }
}

// The light of the surroundings through a closed glass.
#test
{
    for hasTop in [false, true]
    {
        const Width  = 160_u32
        const Height = 120_u32
        let device = TracedTrial.open(hasTop)
        defer CpuDevice.close(device)
        var trial          = TracedTrial.create(device)
        let panes: [4] f32 = [0.999, 1, 0.5, 0.9999]
        let pane           = trial.texture(2, 2, .R32Float, panes)
        let desc           = GlassRefractionPass.pipelineDesc(hasTop)
        let texels         = trial.run!{Shading.GlassRefractionPush}(desc.shaders, {scene: trial.trace, size: [Width, Height], origin: 0}, func(push: *Shading.GlassRefractionPush, image: u32)
        {
            push.destination = image
        }, Width, Height)
        var seen: u32
        for i in texels.count / 4
        {
            seen += texels[i * 4 + 3] > 0 ? 1 : 0
        }

        Swag.require(seen > 5, Format.toString("% pixels see through the glass", seen))

        // Where the image has a pane, the ray starts just before it.
        discard trial.run!{Shading.GlassRefractionPush}(desc.shaders, {scene: trial.trace, pane: pane, size: [2, 2], origin: 0}, func(push: *Shading.GlassRefractionPush, image: u32)
        {
            push.destination = image
        }, 2, 2)
    }
}

// Requires texels that see everything, others that see nothing, and some between, in the last channel.
private func requireBoth(texels: [..] const f32)
{
    var none, some, all: u32
    for i in texels.count / 4
    {
        let value = texels[i * 4 + 3]
        none += value < 0.01 ? 1_u32 : 0
        all  += value > 0.99 ? 1_u32 : 0
        some += value > 0.05 and value < 0.95 ? 1_u32 : 0
    }

    Swag.require(none > 10 and some > 30 and all > 200, Format.toString("% texels without light, % between, % with all of it", none, some, all))
}
