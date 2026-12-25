#global internal

using Core

private const SceneWidth  = ScreenScene.Width
private const SceneHeight = ScreenScene.Height

// The ambient occlusion and the shadow of a sun traced through a scene, in software and with ray queries.
#test
{
    for kind in 4_u32
    {
        let device = TracedTwins.open(kind & 1 != 0)
        defer CpuDevice.close(device)
        var twins        = TracedTwins.create(device, kind >= 2)
        let gpu: IDevice = device
        for scale in 1 to 2_u32 where scale == 1 or kind < 2
        {
            let scene   = ScreenScene.create(scale == 2)
            let view    = twins.buffer([scene.view])
            let depth   = twins.texture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
            let normals = twins.texture(SceneWidth, SceneHeight, .Rgba32Float, scene.normals.toSlice())
            let width   = SceneWidth / scale
            let height  = SceneHeight / scale
            let size    = width | (height << 16)

            let occlusion = ScreenSpaceLighting.tracedOcclusionSource()
            let open      = twins.compare!{Shading.TracedOcclusionPush}(ScreenSpaceLighting.tracedOcclusionShaders(gpu, occlusion), {scene: twins.trace, view: view, depth: depth, normals: normals, radius: 1.5, size: size, falloff: 0.6, rays: 2 | (scale << 8)}, func(push: *Shading.TracedOcclusionPush, image: u32)
            {
                push.destination = image
            }, width, height, 2e-3)
            requireBoth(open.toSlice())

            let shadow = ScreenSpaceLighting.tracedShadowSource()
            let toward = Shading.normalize([0.6, 1, 0.4])
            let lit    = twins.compare!{Shading.TracedShadowPush}(ScreenSpaceLighting.tracedShadowShaders(gpu, shadow), {scene: twins.trace, view: view, depth: depth, normals: normals, size: size, rays: 3 | (scale << 8), reach: 40, toward: [toward.x, toward.y, toward.z, scale == 1 ? 0.05_f32 : 0]}, func(push: *Shading.TracedShadowPush, image: u32)
            {
                push.destination = image
            }, width, height, 2e-3)
            requireBoth(lit.toSlice())
        }
    }
}

// The rays of the reflections that go to the scene, with the lights, the emitters and the probes at their hits.
#test
{
    for kind in 6_u32
    {
        let hasProbes = kind >= 2
        let hasCache  = kind >= 4
        let device    = TracedTwins.open(kind & 1 != 0)
        defer CpuDevice.close(device)
        let traced = TracedTwins.create(device, false)
        Swag.require(traced.renderer.rayScene.frame.counts[0] != 0 and traced.renderer.rayScene.frame.counts[3] & TraceFrameData.EmittersLitFlag != 0)
        let scene  = ScreenScene.create(kind == 2)
        var probes = ProbeScene.create(false, isCentered: true)
        let views:      [1] Shading.ScreenView = [scene.view]
        let parameters: [1] Shading.ReflectionParameters = [{raySize: [SceneWidth, SceneHeight], scale: 1, samples: 8, maxRoughness: 1, screenRoughness: -1, distance: 30}]
        var random:     Random.Generator
        var rays:       Array!{Shading.ReflectionMiss}

        // Rays around the normals, after the header that counts them.
        rays.add({})
        for depth, i in scene.depth where depth < 1
        {
            let n = scene.normals[i]
            let d = Shading.normalize(Shading.probeDecode([n.x * 2 - 1, n.y * 2 - 1]) + cast(Shading.F32x3, [random.nextF32(-0.7, 0.7), random.nextF32(-0.7, 0.7), random.nextF32(-0.7, 0.7)]))
            rays.add({cast([3] f32, d), cast(u32, i)})
        }

        let count = cast(u32, rays.count - 1)
        rays[0].cell = count
        probes.constant.params[2] = hasCache ? 1.0_f32 : 1.5_f32
        let constants: [1] GpuProbeVolume = [probes.constant]
        var twins:     ShaderTwins
        twins.device    = device
        twins.tolerance = 2e-3
        twins.strays    = 24
        twins.add(views)
        twins.add(parameters)
        twins.add(rays.toSlice())
        twins.add(constants)
        twins.add(probes.data.toSlice())
        twins.addEmpty(4096 * 32)
        twins.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
        twins.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.normals.toSlice())
        probes.addAtlases(ref twins, ref random)
        twins.addImage(SceneWidth, SceneHeight, .Rgba32Float)
        twins.addImage(SceneWidth, SceneHeight, .Rgba16Float)
        for table, i in [8_u32, 9, 12, 4]
        {
            twins.links.add({3, cast(u32, ProbeScene.Atlases + i), table})
        }

        // Several groups can write the same cell of the cache, in any order.
        twins.skipped = 6
        let glsl = TracedReflections.traceSource(kind & 1 != 0)
        let push = Shading.ReflectionTracePush{scene: traced.trace, probeVolume: hasProbes ? 1 : 0, cache: hasCache ? 0 : 0xFFFFFFFF}
        twins.compare!{Shading.ReflectionTracePush}(TracedReflections.traceShaders(glsl, kind & 1 != 0), push, func(push: *Shading.ReflectionTracePush, tables: [..] const u32)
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
        }, [(count + 63) / 64, 1, 1])

        var hits, misses, skips, lit, learned: u32
        for ray in Swag.makeSlice(cast([*] const Shading.F32x4, twins.swag[6].toSlice().buffer), SceneWidth * SceneHeight)
        {
            hits   += ray.w == 1 ? 1 : 0
            misses += ray.w == 0 and Swag.vecAny(ray.xyz != 0) ? 1 : 0
            skips  += ray.w == -2 ? 1 : 0
        }

        for light in Swag.makeSlice(cast([*] const Shading.F32x4, twins.swag[7].toSlice().buffer), SceneWidth * SceneHeight)
        {
            lit += light.x > 0.01 ? 1 : 0
        }

        for entry, i in Swag.makeSlice(cast([*] const Shading.U32x4, twins.swag[5].toSlice().buffer), 8192) where i % 2 == 0
        {
            learned += entry.w != 0 ? 1 : 0
        }

        Swag.require(hits > 60 and misses > 20 and lit > 50 and (learned > 10) == hasCache,
                     Format.toString("% hits, % misses, % without a ray, % with light, % cells of the cache", hits, misses, skips, lit, learned))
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
