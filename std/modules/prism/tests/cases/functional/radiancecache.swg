#global private

using Core, Core.Math

// World cells use floor so negative coordinates stay in the same half-meter partition as in the shaders.
#test
{
    Swag.require(RadianceCacheCell.at({0.49, 0, -0.01}) == [0, 0, -1])
    Swag.require(RadianceCacheCell.at({0.5, 1, -0.5}) == [1, 2, -1])
    Swag.require(RadianceCacheCell.hash([-4, 3, 9]) == 0x351E5315)
    Swag.require(RadianceCacheCell.hash([-4, 3, 10]) == 0x67807CA9)
}

// Linear probing keeps colliding world cells distinct, and updates retain their running mean.
#test
{
    let first = [0, 0, 0]
    var second: [3] s32
    for candidate in 1 until 128
    {
        let cell: [3] s32 = [cast(s32, candidate), 0, 0]
        if (RadianceCacheCell.hash(cell) & 1) == (RadianceCacheCell.hash(first) & 1)
        {
            second = cell
            break
        }
    }

    Swag.require(second != first)
    var cache: RadianceCacheModel
    cache.init(2)
    Swag.require(cache.update(first, {1, 2, 3}))
    Swag.require(cache.update(second, {4, 5, 6}))
    Swag.require(cache.update(first, {3, 4, 5}))

    var found: Vector3
    Swag.require(cache.lookup(first, ref found))
    Swag.require(found.isEqualEpsilon({2, 3, 4}, 1e-6))
    Swag.require(cache.lookup(second, ref found))
    Swag.require(found == Vector3{4, 5, 6})
    Swag.require(not cache.lookup([20, 20, 20], ref found))
    Swag.require(not cache.update([20, 20, 20], {1, 1, 1}))
}

// Saturation halves the retained sample count before accepting a new sample.
#test
{
    var cache: RadianceCacheModel
    cache.init(2)
    let cell = [3, -2, 1]
    for _ in 4096
    {
        Swag.require(cache.update(cell, {2, 2, 2}))
    }

    Swag.require(cache.update(cell, {4, 4, 4}))
    var found: Vector3
    Swag.require(cache.lookup(cell, ref found))
    Swag.require(found.isEqualEpsilon({2 + 2.0 / 2049, 2 + 2.0 / 2049, 2 + 2.0 / 2049}, 1e-5))
}

// The CPU model follows the shader's fixed-point quantization and radiance clamp.
#test
{
    var cache: RadianceCacheModel
    cache.init(2)
    let cell = [-1, 2, 3]
    Swag.require(cache.update(cell, {0.001, 64, 70}))

    var found: Vector3
    Swag.require(cache.lookup(cell, ref found))
    Swag.require(found == Vector3{0, 64, 64})

    Swag.require(cache.update(cell, {0.01, 0, 0}))
    Swag.require(cache.lookup(cell, ref found))
    Swag.require(found.isEqualEpsilon({3.0 / 512, 32, 32}, 1e-6))
}

// Two probes see the same white patch, one through red glass. The probe results retain the path
// filter, while both observations contribute the same local light to the shared cache.
// The two shaders retain that behavior through both a thin pane and an absorbing shell.
#test
{
    const Rays        = 64_u32
    const FirstMoving = ProbeVolume.FixedRays
    const Tint        = 2 * 2 * Rays
    for mode in 8_u32
    {
        let deferred = (mode & 1) != 0
        let factors  = (mode & 2) != 0
        let shell    = (mode & 4) != 0
        let device = TracedTrial.open(deferred)
        defer CpuDevice.close(device)
        let gpu: IDevice = device
        var scene: Scene
        scene.materials.add({baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 1, ior: 1})
        var glass = Material{baseColor: {1, 0.125, 0.25, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1}
        if shell
        {
            glass.baseColor = {1, 1, 1, 1}
            glass.volume    = {thickness: 0.1, attenuationDistance: 0.1, attenuationColor: {1, 0.125, 0.25}}
        }
        scene.materials.add(glass)
        var floor = primitiveOf(0)
        addQuad(ref floor, {-1, 0, 1}, {2, 0, 0}, {0, 0, -2})
        var pane = primitiveOf(1)
        addQuad(ref pane, {0.2, 0.4, 0.3}, {0.6, 0, 0}, {0, 0, -0.6})
        if shell
        {
            addQuad(ref pane, {0.2, 0.3, -0.3}, {0.6, 0, 0}, {0, 0, 0.6})
        }
        var shapes: Array!{Primitive}
        shapes.add(#move floor)
        shapes.add(#move pane)
        placeMesh(ref scene, #move shapes)

        var renderer = expect Renderer.create(gpu, {brdfTableSize: 8, brdfTableSamples: 4})
        renderer.settings = cpuRenderSettings()
        renderer.settings.environmentIntensity = 0
        renderer.settings.screenSpace.enabled = true
        renderer.settings.tracedReflections.enabled = true
        renderer.settings.shadows.traced.enabled = true
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        let sun = Matrix4x4.createLookAt({}, {1, -1, 0}, {0, 0, 1}).inverted()
        discard world.addLight(Light{kind: .Directional, intensity: 4}, sun)
        let target = expect gpu.createTarget({width: 16, height: 12})
        defer gpu.destroyTarget(target)
        var camera: OrbitCamera
        camera.fit(scene.bounds())
        for _ in 2
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        var probes = ProbeScene.create(false, isCentered: true, seed: 1)
        let dataTexels = probes.data.count
        probes.data.clear()
        probes.data.resize(dataTexels)
        probes.constant.rotation = [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0]]
        probes.schedule[5] = [2, 0, 0, 0]
        for slot in 2_u32
        {
            let grid: Shading.S32x3 = [cast(s32, slot), 1, 0]
            let probe = probes.constant.indexAt(0, grid)
            let key   = cast #bit (Shading.U32x3, grid) ^ probes.constant.cascades[0].scaleKey
            let place = cast #bit (Shading.U32x3, cast(Shading.F32x3, [slot == 0 ? 0.1 : -0.2, 0.3, 0.1]))
            probes.schedule[6][slot] = probe
            probes.data[probe * 3]     = [place.x, place.y, place.z, Shading.ProbeActive]
            probes.data[probe * 3 + 1] = [key.x, key.y, key.z, 1]
            probes.data[probe * 3 + 2] = [ProbeScene.Frame, 0, 0, 0]
        }

        for ray in Rays
        {
            probes.schedule[probes.schedule.count - Rays + ray] = cast #bit (Shading.U32x4, cast(Shading.F32x4, [0, -1, 0, 0]))
        }

        var trial: StageTrial
        trial.device = device
        trial.add([probes.constant])
        trial.addEmpty((Tint + 2 * Rays) * 16)
        trial.add(probes.data.toSlice())
        trial.add(probes.schedule.toSlice())
        trial.addEmpty(RadianceCache.Capacity * RadianceCache.EntryBytes)
        var hits: Array!{Shading.U32x4}
        hits.resize(1 + 6 * Rays)
        hits[0] = [0, 1, 1, 0]
        trial.add(hits.toSlice())
        trial.links.add({0, cast(u32, ProbeScene.Schedule), 3})
        let work = trial.createWork(gpu)
        let rays = ref renderer.rayScene
        Swag.require(rays.frame.hasTop() == deferred)
        Swag.require(rays.factorGlassMaterials == 1 and GlobalIllumination.factorTrace(rays))
        const BaseColor = cast(u32, TextureSlot.BaseColor)
        rays.retexture(1, BaseColor, 13)
        Swag.require(rays.factorGlassMaterials == 0 and not GlobalIllumination.factorTrace(rays))
        rays.retexture(1, BaseColor, 0)
        Swag.require(rays.factorGlassMaterials == 1 and GlobalIllumination.factorTrace(rays))
        let trace = rays.tables()
        let push = Shading.ProbeTracePush{scene: trace, volume: work.tables[0], rays: work.tables[1], data: work.tables[2],
                                          cache: work.tables[4], hits: deferred ? work.tables[5] : 0, cacheTint: Tint}
        var list: CommandList
        list.setPipeline(expect gpu.createComputePipeline({shaders: GlobalIllumination.traceShaders(deferred, false, glass: factors),
                                                            pushConstantBytes: #sizeof(Shading.ProbeTracePush)}))
        list.setPushConstants(push)
        list.dispatch(2, 2, 1)
        list.barrier(Barrier.ofBuffer(work.buffers[1], .ShaderWrite, .ShaderWrite))
        if deferred
        {
            list.barrier(Barrier.ofBuffer(work.buffers[5], .ShaderWrite, .ShaderRead))
            list.setPipeline(expect gpu.createComputePipeline({shaders: GlobalIllumination.traceShaders(true, false, lights: true, glass: factors),
                                                                pushConstantBytes: #sizeof(Shading.ProbeTracePush)}))
            list.setPushConstants(push)
            list.dispatch(4, 1, 1)
            list.barrier(Barrier.ofBuffer(work.buffers[1], .ShaderWrite, .ShaderWrite))
        }

        list.setPipeline(expect gpu.createComputePipeline({shaders: GlobalIllumination.passShaders(.Cache),
                                                            pushConstantBytes: #sizeof(Shading.ProbePush)}))
        list.setPushConstants(Shading.ProbePush{volume: push.volume, rays: push.rays, data: push.data, target: Tint, cache: push.cache})
        list.dispatch(2, 1, 1)
        discard expect submitList(gpu, ref list)

        let texels = cast([*] const Shading.F32x4, (expect gpu.mapBuffer(work.buffers[1])).buffer)
        for ray in [0_u32, FirstMoving]
        {
            let clear = texels[ray * 2]
            let red   = texels[(Rays + ray) * 2]
            Swag.require(clear.x > 0.3 and Math.abs(clear.x - clear.y) < 1e-4 and Math.abs(clear.x - clear.z) < 1e-4)
            Swag.require(Math.abs(clear.w - 0.8) < 1e-4 and Math.abs(red.w - clear.w) < 1e-4)
            let tint = texels[Tint + Rays + ray]
            Swag.require(Math.abs(red.x - clear.x) < clear.x * 0.01 and Math.abs(red.y - red.x * 0.125) < 1e-4 and Math.abs(red.z - red.x * 0.25) < 1e-4,
                         Format.toString("deferred %, ray %, clear % % %, through glass % % %, transmission % % %", deferred, ray,
                                         clear.x, clear.y, clear.z, red.x, red.y, red.z, tint.x, tint.y, tint.z))
        }

        let directClear = texels[FirstMoving * 2 + 1]
        let directRed   = texels[(Rays + FirstMoving) * 2 + 1]
        Swag.require(directClear.y > 0.3 and Math.abs(directRed.y - directClear.y) < directClear.y * 0.01)
        Swag.require(Math.abs(directRed.z - directRed.y * 0.125) < 1e-4 and Math.abs(directRed.w - directRed.y * 0.25) < 1e-4)
        let cache = cast([*] const Shading.U32x4, (expect gpu.mapBuffer(work.buffers[4])).buffer)
        let address = (Shading.radianceCacheHash([0, 0, 0]) & (RadianceCache.Capacity - 1)) * 2
        let local = cache[address + 1]
        Console.printf("Shared probe cache with deferred light %: RGB sums % % % over % rays\n", deferred, local.x, local.y, local.z, local.w)
        let spread = Math.max(local.x, Math.max(local.y, local.z)) - Math.min(local.x, Math.min(local.y, local.z))
        Swag.require(local.w > Rays and local.x > 0 and spread <= local.x / 100,
                     Format.toString("the shared cell must hold neutral light, got sums % % % across % samples", local.x, local.y, local.z, local.w))
    }
}
