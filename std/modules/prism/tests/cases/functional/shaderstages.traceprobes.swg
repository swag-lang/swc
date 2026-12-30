#global internal

using Core, Core.Math

// Traces the rays of the probes, or lights the hits that they left.
private func traceProbes(trial: *StageTrial, shaders: ShaderSources, push: Shading.ProbeTracePush, groups: [3] u32)
{
    trial.run!{Shading.ProbeTracePush}(shaders, push, func(push: *Shading.ProbeTracePush, tables: [..] const u32)
    {
        push.volume = tables[0]
        push.rays   = tables[1]
        push.data   = tables[2]
        push.cache  = push.cache != 0 ? tables[4] : 0
        push.hits   = push.hits != 0 ? tables[5] : 0
    }, groups)
}

// Coincident lamps share visibility. Collinear lamps on opposite sides of a blocker and
// lamps the same distance away in different directions still need separate queries.
#test
{
    let device = TracedTrial.open(true)
    defer CpuDevice.close(device)
    var traced = TracedTrial.create(device)
    const Coincident = 64_u32
    var lights: Array!{TracedLight}
    for _ in Coincident
    {
        lights.add({kind: cast(u32, LightKind.Point), position: {0, 3.875, 0}, radiance: {1.0 / Coincident, 0, 0}})
    }

    lights.add({kind: cast(u32, LightKind.Point), position: {0, -1, 0}, range: 10, radiance: {0, 25, 0}})
    lights.add({kind: cast(u32, LightKind.Point), position: {-4, 1, 0}, range: 10, radiance: {0, 0, 25 / (1.0 - 1.0 / 16)}})
    let bounds = TracedLightBounds.pack(lights.toSlice(), 0)
    var frame = traced.renderer.rayScene.frame
    frame.counts        = [0, cast(u32, lights.count), 0, 0]
    frame.punctualBounds = traced.buffer(bounds.toSlice())
    traced.trace.world.w = traced.buffer([frame])
    traced.trace.lights.z = traced.buffer(lights.toSlice())

    let down = Gpu.SoftGpu.Image.packSnorm2x16({0, -1})
    let ones = Gpu.SoftGpu.Image.packHalf2x16({1, 1})
    let hit  = cast #bit (Shading.U32x3, cast(Shading.F32x3, [0, 4, 0]))
    let hits: [4] Shading.U32x4 = [[1, 1, 1, 1], [hit.x, hit.y, hit.z, 0],
                                  [down, down, Shading.TraceNone, Shading.TraceNone], [ones, ones, ones, 0]]
    let shaders = GlobalIllumination.traceShaders(true, true, lights: true)
    for samples in [0_u32, 7_u32]
    {
        var trial: StageTrial
        trial.device = device
        let constants: [1] Shading.ProbeConstants = [{}]
        trial.add(constants)
        trial.addEmpty(32)
        for _ in 3
        {
            trial.addEmpty(16)
        }

        trial.add(hits)
        traceProbes(ref trial, shaders, {scene: traced.trace, hits: 1, unboundedSamples: samples}, [1, 1, 1])
        let result = cast([*] const Shading.F32x4, trial.results[1].toSlice().buffer)[0]
        const Pi = ConstF32.Pi
        Swag.require(Math.abs(result.x - cast(f32, Coincident) / Pi) < 1e-4 and result.y == 0 and Math.abs(result.z - 0.6 / Pi) < 1e-4,
                     Format.toString("coincident and separate lamp contributions: %, %, %", result.x, result.y, result.z))
    }
}

// A hit that a trace leaves: its place and the ray, its normals and its sheet, then its lobes.
private struct LeftHit
{
    place, facing, scatter: Shading.U32x4
}

// Requires hits, each of them from a ray of its own, on a surface that has a normal.
private func requireHits(trial: *StageTrial)
{
    let bytes = trial.results[5].toSlice()
    let first = cast([*] const Shading.U32x4, bytes.buffer)[0]
    Swag.require(first.w > 100 and first.x == (first.w + 31) / 32, Format.toString("% hits in % groups", first.w, first.x))
    let hits = Swag.makeSlice(cast([*] LeftHit, bytes.buffer + 16), first.w)
    Slice.sort(hits, func(a, b) => a.place.w <=> b.place.w)
    for i in 1 until hits.count
    {
        Swag.require(hits[i].place.w != hits[i - 1].place.w, "two hits have the same ray")
    }
}

// Requires light behind the sheets, whose sums are in the data of the probes.
private func requireSheets(trial: *StageTrial)
{
    let bytes  = trial.results[2].toSlice()
    let texels = Swag.makeSlice(cast([*] const Shading.U32x4, bytes.buffer), bytes.count / 16)
    var count, light: f64
    for i in texels.count - 4 * Shading.SheetCells until texels.count - 2 * Shading.SheetCells where i % 2 == 0
    {
        count += texels[i].y
        light += cast(f64, texels[i + 1].x) + texels[i + 1].y + texels[i + 1].z
    }

    Swag.require(light == 0 or count > 0, "light behind the sheets that no ray brings")
}

// The rays of the probes, in a scene with glass, sheets and emitters or with neither, and the pass that lights their hits. The last
// scene is on the layers of a terrain.
#test
{
    for setup in 3
    {
        let hasTop = setup == 1
        let device = TracedTrial.open(hasTop)
        defer CpuDevice.close(device)
        let traced = TracedTrial.create(device, setup == 2 ? .Terrain : .None)
        for kind in hasTop ? 6_u32 : 3_u32
        {
            // Rich, rich with the emitters for the image and the cache, plain, then the light of the hits of the two, and a trace that leaves them.
            let isDiffuse = kind == 2 or kind == 4
            let isLight   = kind == 3 or kind == 4
            let isLeft    = kind == 5
            var random: Random.Generator
            var probes    = ProbeScene.create(false, isCentered: true)
            probes.constant.schedule[2] = kind == 1 ? 1 : 0
            probes.constant.schedule[3] = 0

            // The probes of the plain scene have to find their place again.
            probes.constant.schedule[1] = kind == 2 ? ProbeScene.Frame : 12
            var hits: Array!{Shading.U32x4}
            hits.add([0, 1, 1, 0])
            if isLight
            {
                const Wanted: [6] u32 = [1, 3, 5, 7, 12, 0]
                for i in 640_u32
                {
                    let place = cast #bit (Shading.U32x3, cast(Shading.F32x3, [random.nextF32(-3, 3), random.nextF32(0.02, 2), random.nextF32(-3, 3)]))
                    let up    = (random.nextU32() & 0x3FFF) | ((random.nextU32() & 0x1FFF) << 16)
                    let light = Gpu.SoftGpu.Image.packHalf2x16({random.nextF32(), random.nextF32()})
                    let state = (random.nextU32() & ~31_u32) | (isDiffuse ? 1_u32 : Wanted[i % 6])
                    hits.add([place.x, place.y, place.z, (i * 2) | (i % 5 == 0 ? 0x80000000_u32 : 0)])
                    hits.add([up, up, Shading.TraceNone, Shading.TraceNone])
                    hits.add([light, light, light, state])
                }

                hits[0].w = 640
            }

            let constants: [1] Shading.ProbeConstants = [probes.constant]
            var trial:     StageTrial
            trial.device    = device
            trial.add(constants)
            trial.add(probes.rays.toSlice())
            trial.add(probes.data.toSlice())
            trial.add(probes.schedule.toSlice())
            trial.addEmpty(4096 * 32)
            if isLeft
            {
                hits.resize(1 + 3 * ProbeScene.Listed * ProbeScene.Rays)
            }

            trial.add(hits.toSlice())
            probes.addAtlases(ref trial, ref random)
            for table, i in [6_u32, 7, 8, 2]
            {
                trial.links.add({0, cast(u32, ProbeScene.Atlases + i), table})
            }

            trial.links.add({0, cast(u32, ProbeScene.Schedule), 3})
            let shaders = GlobalIllumination.traceShaders(hasTop, isDiffuse, isLight)
            let groups  = isLight ? cast([3] u32, [20, 1, 1]) : cast([3] u32, [ProbeScene.Rays / 32, ProbeScene.Listed, 1])
            traceProbes(ref trial, shaders, {scene: traced.trace, cache: kind == 1 ? 1 : 0, hits: isLight or isLeft ? 1 : 0}, groups)

            // Rays end on surfaces and in the open, and most bring light back.
            var found, missed, lit, changed: u32
            let texels = cast([*] const Shading.F32x4, trial.results[1].toSlice().buffer)
            for i in ProbeScene.Listed * ProbeScene.Rays
            {
                let ray = texels[i * 2]
                found   += ray.w > 0 and ray.w < 1e20 ? 1 : 0
                missed  += ray.w > 1e20 ? 1 : 0
                lit     += ray.x > 0.01 ? 1 : 0
                changed += Swag.vecAny(ray != probes.rays[i * 2]) ? 1 : 0
            }

            Swag.require(found > 300 and missed > 200 and lit > 300 and changed > 300, Format.toString("kind %: % hits, % misses, % with light, % changed", kind, found, missed, lit, changed))
            if isLeft
            {
                requireHits(ref trial)
            }

            if not isLight and not isDiffuse
            {
                requireSheets(ref trial)
            }
        }
    }
}

// Both traversals keep the same light and ray distances through factor-only coverage, including rays
// that see or reflect the studio environment.
#test
{
    compareProbeFactors(false)
    compareProbeFactors(true)
    compareProbeFactors(true, deferred: true)
    compareProbeFactors(false, studio: true)
    compareProbeFactors(true, studio: true)
    compareProbeFactors(true, deferred: true, studio: true)
    compareProbeFactors(false, studio: true, emitters: true)
    compareProbeFactors(true, studio: true, emitters: true)
    compareProbeFactors(true, deferred: true, studio: true, emitters: true)
    compareProbeFactors(false, emitters: true, sheets: true)
    compareProbeFactors(true, deferred: true, emitters: true, sheets: true)
}

private func compareProbeFactors(hasTop: bool, deferred = false, studio = false, emitters = false, sheets = false)
{
    let device = TracedTrial.open(hasTop)
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {brdfTableSize: 16, brdfTableSamples: 16})
    renderer.settings = cpuRenderSettings()
    renderer.settings.globalIllumination.enabled = true
    renderer.settings.tracedReflections.enabled  = hasTop
    renderer.settings.environmentIntensity       = studio ? 1 : 0

    var scene = screenCube()
    scene.materials.add({baseColor: {0.5, 0.6, 0.9, 0.65}, metallic: 0, alphaMode: .Blend, doubleSided: true})
    if studio
    {
        scene.materials[0].metallic  = 0.6
        scene.materials[0].roughness = 0.1
    }
    if emitters
    {
        scene.materials[0].emissive = {0.6, 0.2, 0.1}
    }
    if sheets
    {
        scene.materials[0].alphaMode = .Opaque
        scene.materials[0].diffuseTransmission = {factor: 0.55, color: {0.3, 0.8, 0.9}}
    }

    scene.meshes[0].primitives[0].material = 0
    scene.nodes[0].scale = {2, 0.25, 2}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let sun = Matrix4x4.createLookAt({0, 0, 0}, {-0.6, -1, -0.4}, {0, 1, 0}).inverted()
    discard world.addLight(Light{kind: .Directional, intensity: 3}, sun)
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    let rays = ref renderer.rayScene
    let tables = rays.tables()
    let usesFactors = func|emitters|(scene: *const RayScene) => emitters ? GlobalIllumination.emitterFactorTrace(scene) : GlobalIllumination.factorTrace(scene)
    Swag.require((rays.frame.counts.x > 0) == emitters)
    Swag.require(rays.frame.hasTop() == hasTop)
    Swag.require(rays.placedCount() == 1 and usesFactors(rays))
    Swag.require(rays.hasDiffuseSheets == sheets)

    const Tex = cast(u32, TextureSlot.BaseColor)
    let material = rays.primitives[rays.placedInstance(0).primitive].material
    rays.retexture(material, Tex, 13)
    Swag.require(not usesFactors(rays))
    rays.retexture(material, Tex, 0)
    Swag.require(usesFactors(rays))
    if sheets
    {
        const Tint = cast(u32, TextureSlot.DiffuseTransmissionColor)
        rays.retexture(material, Tint, 13)
        Swag.require(not usesFactors(rays))
        rays.retexture(material, Tint, 0)
        Swag.require(usesFactors(rays))
    }
    let environment = rays.frame.environment.x
    let flags       = rays.frame.counts.w
    Swag.require(environment == (studio ? 1 : 0) and (flags & Shading.FramePanorama) == 0)
    rays.frame.environment.x = 13
    Swag.require(usesFactors(rays))
    rays.frame.counts.w |= Shading.FramePanorama
    Swag.require(not usesFactors(rays))
    rays.frame.environment.x = 0
    Swag.require(usesFactors(rays))
    rays.frame.environment.x = environment
    rays.frame.counts.w      = flags
    let meshCount = rays.frame.counts.x
    rays.frame.counts.x = emitters ? 0 : 1
    Swag.require(not usesFactors(rays))
    rays.frame.counts.x = meshCount
    rays.frame.irradiance.w = 1
    Swag.require(not usesFactors(rays))
    rays.frame.irradiance.w = 0
    Swag.require(usesFactors(rays))

    var reference: Array!{u8}
    for factors in [false, true]
    {
        var random: Random.Generator
        random.seedU32(31337)
        var probes = ProbeScene.create(false, isCentered: true, seed: 8)
        probes.constant.schedule[3] = cast(u32, sheets)
        let constants: [1] Shading.ProbeConstants = [probes.constant]
        var trial = StageTrial{device: device}
        trial.add(constants)
        trial.add(probes.rays.toSlice())
        trial.add(probes.data.toSlice())
        trial.add(probes.schedule.toSlice())
        trial.addEmpty(16)
        trial.addEmpty(deferred ? (1 + 3 * ProbeScene.Rays * ProbeScene.Listed) * 16 : 16)
        probes.addAtlases(ref trial, ref random)
        for table, i in [6_u32, 7, 8, 2]
        {
            trial.links.add({0, cast(u32, ProbeScene.Atlases + i), table})
        }

        trial.links.add({0, cast(u32, ProbeScene.Schedule), 3})
        let meshFactors = factors and emitters ? (sheets ? MeshProbeFactors.Sheets : .Opaque) : .None
        let shaders = GlobalIllumination.traceShaders(hasTop, false, factors: factors and not emitters, emitterFactors: meshFactors)
        if meshFactors != .None
        {
            Swag.require(shaders.name == (sheets ? "probetrace.sheets.factors.comp" : "probetrace.emitters.factors.comp"))
        }

        let groups  = [ProbeScene.Rays / 32, ProbeScene.Listed, 1_u32]
        traceProbes(ref trial, shaders, {scene: tables, hits: deferred ? 1 : 0}, groups)
        if deferred
        {
            let hits = cast([*] const u32, trial.results[5].toSlice().buffer)[3]
            Swag.require(hits > 0)
            for table in [1, 2, 5]
            {
                trial.contents[table] = #move trial.results[table]
            }

            trial.results.clear()
            let lights = GlobalIllumination.traceShaders(true, false, lights: true, factors: factors and not emitters, emitterFactors: meshFactors)
            if meshFactors != .None
            {
                Swag.require(lights.name == (sheets ? "probelight.sheets.factors.comp" : "probelight.emitters.factors.comp"))
            }

            traceProbes(ref trial, lights, {scene: tables, hits: 1}, [(hits + 31) / 32, 1, 1])
        }

        let result = trial.results[1].toSlice()
        if factors
        {
            Swag.require(Slice.equals(reference.toSlice(), result))
        }
        else
        {
            reference.add(result)
            let texels = cast([*] const Shading.F32x4, result.buffer)
            var found, missed, lit: u32
            for i in ProbeScene.Rays * ProbeScene.Listed
            {
                let ray = texels[i * 2]
                found  += ray.w > 0 and ray.w < 1e20 ? 1 : 0
                missed += ray.w > 1e20 ? 1 : 0
                lit    += ray.x > 0.01 ? 1 : 0
            }

            Swag.require(found > 40 and missed > 200 and lit > 20,
                         Format.toString("% hits, % misses, % with light", found, missed, lit))
        }
    }
}

// A probe looking down sees a polished reflector, whose next hit is an unlit
// panel above the probe. An out-of-range light cannot change that reflected color.
#test
{
    const Color: Shading.F32x3 = [0.8, 0.4, 0.2]
    let device = TracedTrial.open(false)
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    var dark = expect Environment.neutral(gpu)
    dark.intensity = 0
    var renderer = expect Renderer.create(gpu, {brdfTableSize: 16, brdfTableSamples: 16, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()

    var random: Random.Generator
    random.seedU32(17)
    var probes = ProbeScene.create(false, isCentered: true, seed: 17)
    probes.constant.rotation = [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0]]
    var grid: Shading.S32x3
    let probe = probes.constant.activeIndex(0, ref grid)
    let pattern = ((probe ^ (probe >> 3)) * #wrap 0x9E3779B9_u32) >> 30
    let down = cast #bit (Shading.U32x4, cast(Shading.F32x4, [0, pattern >> 1 ? 1 : -1, 0, 0]))
    let ray  = ProbeVolume.FixedRays
    probes.schedule[probes.schedule.count - ProbeScene.Rays + ray] = down

    for mode in [0_u32, 1, 2]
    {
        var scene: Scene
        var mesh: Mesh
        var mirror = primitiveOf(0)
        addQuad(ref mirror, {-16, -3, -16}, {0, 0, 32}, {32, 0, 0})
        mesh.primitives.add(#move mirror)
        if mode != 0
        {
            var panel = primitiveOf(1)
            addQuad(ref panel, {-16, 3, -16}, {32, 0, 0}, {0, 0, 32})
            mesh.primitives.add(#move panel)
        }

        scene.meshes.add(#move mesh)
        scene.materials.add({baseColor: {1, 1, 1, 1}, metallic: 1, roughness: 0})
        scene.materials.add({baseColor: {Color.x, Color.y, Color.z, 1}, metallic: 0, unlit: true})
        scene.nodes.add(Node{mesh: 0})
        scene.roots.add(0)

        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        if mode == 2
        {
            let placement = Matrix4x4.createTranslation({40, 4, 0})
            discard world.addLight(Light{kind: .Point, intensity: 1, range: 0.1}, placement)
        }

        var rays: RayScene
        defer rays.release(gpu)
        expect rays.upload(gpu, ref scene, ref renderer)
        expect rays.prepareFrame(gpu, ref world, {}, ref dark, renderer.clampSampler, {}, {}, {})
        expect rays.writeFrame(gpu, 0)
        Swag.require(((rays.frame.counts.w & Shading.FrameUnlitSurfaces) != 0) == (mode != 0))
        Swag.require(rays.frame.environment.x == 0 and rays.frame.counts.x == 0 and rays.frame.counts.y == (mode == 2 ? 1 : 0))

        var trial = StageTrial{device: device}
        probes.addTo(ref trial)
        trial.addEmpty(16)
        trial.addEmpty(16)
        probes.addAtlases(ref trial, ref random)
        for table, index in [6_u32, 7, 8]
        {
            trial.links.add({0, cast(u32, ProbeScene.Atlases + index), table})
        }

        let shaders = GlobalIllumination.traceShaders(false, false, factors: GlobalIllumination.factorTrace(ref rays))
        traceProbes(ref trial, shaders, {scene: rays.tables()}, [ProbeScene.Rays / 32, 1, 1])
        let result = cast([*] const Shading.F32x4, trial.results[1].toSlice().buffer)[ray * 2]
        Swag.require(result.w > 1 and result.w < 5)
        let expected = mode != 0 ? Color : cast(Shading.F32x3, [0, 0, 0])
        Swag.require(Swag.vecAll(Swag.abs(result.xyz - expected) < 0.01),
                     Format.toString("panel case % returned % % %", mode, result.x, result.y, result.z))
    }
}

// Unlit probes retain color maps, masked coverage and visibility with either traversal.
#test
{
    for hardware in [false, true]
    {
        let device = TracedTrial.open(hardware)
        defer CpuDevice.close(device)
        device.useThreadPool(false)
        var traced = TracedTrial.create(device, .Cutouts, unlit: true)
        let rays   = ref traced.renderer.rayScene
        Swag.require(rays.traceMaterials == .Cutout and rays.onlyUnlitSurfaces())

        var reference: Array!{u8}
        for specialized in [false, true]
        {
            var random: Random.Generator
            random.seedU32(17)
            var probes = ProbeScene.create(false, isCentered: true, seed: 17)
            var trial = StageTrial{device: device}
            probes.addTo(ref trial)
            trial.addEmpty(16)
            trial.addEmpty(16)
            probes.addAtlases(ref trial, ref random)
            for table, index in [6_u32, 7, 8]
            {
                trial.links.add({0, cast(u32, ProbeScene.Atlases + index), table})
            }

            let shaders = GlobalIllumination.traceShaders(hardware, false, unlit: specialized)
            traceProbes(ref trial, shaders, {scene: rays.tables(), hits: hardware ? 1 : 0}, [ProbeScene.Rays / 32, ProbeScene.Listed, 1])
            let bytes = trial.results[1].toSlice()
            if specialized
            {
                Swag.require(reference.toSlice() == bytes)
            }
            else
            {
                reference.add(bytes)
                let texels = cast([*] const Shading.F32x4, bytes.buffer)
                var coloredHits: u32
                for index in ProbeScene.Rays * ProbeScene.Listed
                {
                    let ray = texels[index * 2]
                    coloredHits += ray.w > 0 and ray.w < 1e20 and ray.x > 0.01 ? 1 : 0
                }

                Swag.require(coloredHits > 20)
            }

            let hits = cast([*] const Shading.U32x4, trial.results[5].toSlice().buffer)
            Swag.require(hits[0].w == 0)
        }

        // A newly lit material must select the general shader on the next frame.
        var material = rays.materials[0]
        material.flags &= ~RayScene.UnlitFlag
        rays.replaceTracedMaterial(0, material)
        Swag.require(not rays.onlyUnlitSurfaces())
    }
}
