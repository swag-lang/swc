#global internal

using Core

// Rays through the hierarchical depth, for reflections, and for diffuse light with the light of the probes at their hits.
#test
{
    for kind in 6_u32
    {
        let isDiffuse                         = kind >= 2
        let hasProbes                         = kind >= 4
        let scale                             = 1 + kind % 2
        let scene                             = ScreenScene.create(kind == 1 or kind == 5)
        let probes                            = ProbeScene.create(false, isCentered: true)
        let views:     [1] Shading.ScreenView = [scene.view]
        let constants: [1] GpuProbeVolume     = [probes.constant]
        var random:    Random.Generator
        var twins:     ShaderTwins
        twins.tolerance = 2e-3
        twins.strays    = 8
        twins.add(views)
        twins.add(constants)
        twins.add(probes.data.toSlice())
        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, scene.depth.toSlice())
        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, scene.normals.toSlice())
        twins.addLevels(ScreenScene.PyramidWidth, ScreenScene.PyramidHeight, 6, .Rgba32Float, pyramidOf(ref scene, 6).toSlice())

        var reflectance, light: Array!{Shading.F32x4}
        for i in scene.depth.count
        {
            reflectance.add([random.nextF32(), random.nextF32(), random.nextF32(), i % 9 == 0 ? 0.0_f32 : 1])
        }

        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, reflectance.toSlice())
        let small = probes.volume.atlasSize(ProbeVolume.IrradianceTexels)
        for cast(u64, small.width) * small.height
        {
            light.add([random.nextF32(), random.nextF32(0, 3), random.nextF32(), 1])
        }

        twins.addTexture(small.width, small.height, .Rgba32Float, light.toSlice())
        let large = probes.volume.atlasSize(ProbeVolume.VisibilityTexels)
        light.clear()
        for cast(u64, large.width) * large.height
        {
            let distance = random.nextF32(0.3, 2)
            light.add([distance, distance * distance + random.nextF32(0, 0.1), 0, 0])
        }

        twins.addTexture(large.width, large.height, .Rgba32Float, light.toSlice())
        twins.addImage(ScreenScene.Width / scale, ScreenScene.Height / scale, .Rgba32Float)
        twins.addImage(ScreenScene.Width / scale, ScreenScene.Height / scale, .Rgba16Float)

        // The atlases, their sampler, then the data of the probes.
        for table, i in [7_u32, 8, 11, 2]
        {
            twins.links.add({1, cast(u32, ProbeScene.Atlases + i), table})
        }

        let push = Shading.ScreenTracePush{levels: 6, scale: scale, iterations: 48, size: [ScreenScene.Width / scale, ScreenScene.Height / scale], maxRoughness: 0.5, thickness: 0.1, distance: 10, probeVolume: hasProbes ? 1 : 0}
        let body = ScreenSpaceLighting.diffuseTraceBody()
        twins.compareScreen!{Shading.ScreenTracePush}("trace.comp", isDiffuse ? cast(string, body) : ScreenSpaceLighting.TraceSource, push, func(push: *Shading.ScreenTracePush, tables: [..] const u32)
        {
            push.view        = tables[0]
            push.probeVolume = push.probeVolume != 0 ? tables[1] : 0
            push.probeData   = tables[2]
            push.depth       = tables[3]
            push.normals     = tables[4]
            push.hzb         = tables[5]
            push.reflectance = tables[6]
            push.destination = tables[9]
            push.hitLight    = tables[10]
        }, [12 / scale, 8 / scale, 1], defines: isDiffuse ? ScreenSpaceLighting.DiffuseTrace : "")

        // Some rays hit, and the probes light some of them.
        var hits, lit: u32
        let count = ScreenScene.Width / scale * (ScreenScene.Height / scale)
        for ray in Swag.makeSlice(cast([*] const Shading.F32x4, twins.swag[3].toSlice().buffer), count)
        {
            hits += ray.w >= 1 ? 1 : 0
        }

        for value in Swag.makeSlice(cast([*] const Shading.F32x4, twins.swag[4].toSlice().buffer), count)
        {
            lit += value.w > 0 ? 1 : 0
        }

        Swag.require(hits > 10 and (lit > 5) == hasProbes, Format.toString("% hits, % with light", hits, lit))
    }
}

// The light that the rays bring, from the previous frame and from the probes, with a cut or not.
#test
{
    for kind in 8_u32
    {
        let isDiffuse       = kind >= 4
        let hasProbes       = kind >= 6
        let scale           = 1 + kind % 2
        let scene           = ScreenScene.create(kind % 4 == 3)
        let views:  [1] Shading.ScreenView = [scene.view]
        let isCut:  [1] f32 = [kind == 2 or kind == 7 ? 1.0_f32 : 0]
        let guide           = guideOf(ref scene, scale)
        var random: Random.Generator
        var rays, hits, lit: Array!{Shading.F32x4}
        for i in guide.count
        {
            let pick = random.nextF32()
            if pick < 0.7
            {
                // A hit on a pixel of the scene, off its center, where the texels that a filter reads would change.
                let x     = random.nextU32() % ScreenScene.Width
                let y     = random.nextU32() % ScreenScene.Height
                let depth = scene.depth[y * ScreenScene.Width + x]
                let uv    = Shading.texelCenter([cast(s32, x), cast(s32, y)], scene.view.viewport.xy)
                rays.add([uv.x + random.nextF32(0.1, 0.4) * scene.view.viewport.z, uv.y - random.nextF32(0.1, 0.4) * scene.view.viewport.w, Swag.min(depth, 0.9999), 1 + random.nextF32()])
            }
            else
            {
                rays.add([random.nextF32(-0.7, 0.7), random.nextF32(-0.7, 0.7), 0, pick < 0.72 ? -1.0_f32 : 0.0_f32])
            }

            hits.add([random.nextF32(), random.nextF32(), random.nextF32(), i % 3 == 0 ? 0.0_f32 : random.nextF32()])
        }

        const LitWidth  = ScreenScene.Width
        const LitHeight = ScreenScene.Height
        for level in 4_u32
        {
            for (LitWidth >> level) * (LitHeight >> level)
            {
                lit.add([random.nextF32(), random.nextF32() < 0.02 ? 80.0_f32 : random.nextF32(), random.nextF32(), random.nextF32() < 0.1 ? 1.0_f32 : 0])
            }
        }

        var twins: ShaderTwins
        twins.tolerance = 2e-3
        twins.add(views)
        twins.addTexture(ScreenScene.Width / scale, ScreenScene.Height / scale, .Rgba32Float, guide.toSlice())
        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, scene.motion.toSlice())
        twins.addTexture(ScreenScene.Width / scale, ScreenScene.Height / scale, .Rgba32Float, rays.toSlice())
        twins.addLevels(LitWidth, LitHeight, 4, .Rgba32Float, lit.toSlice())
        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, scene.previous.toSlice())
        twins.addTexture(ScreenScene.Width / scale, ScreenScene.Height / scale, .Rgba32Float, hits.toSlice())
        twins.addTexture(1, 1, .R32Float, isCut)
        twins.addImage(ScreenScene.Width / scale, ScreenScene.Height / scale, .Rgba16Float)
        twins.addImage(ScreenScene.Width / scale, ScreenScene.Height / scale, .R32Float)
        let push = Shading.ScreenResolvePush{scale: scale, samples: 8, raySize: [ScreenScene.Width / scale, ScreenScene.Height / scale], spread: isDiffuse ? 2.0_f32 : 1, depthTolerance: 0.05, hitLight: hasProbes ? 1 : 0}
        twins.compareScreen!{Shading.ScreenResolvePush}("resolve.comp", ScreenSpaceLighting.ResolveSource, push, func(push: *Shading.ScreenResolvePush, tables: [..] const u32)
        {
            push.view          = tables[0]
            push.guide         = tables[1]
            push.motion        = tables[2]
            push.rays          = tables[3]
            push.lit           = tables[4]
            push.previousDepth = tables[5]
            push.hitLight      = push.hitLight != 0 ? tables[6] : 0
            push.cut           = tables[7]
            push.destination   = tables[8]
            push.hitDistance   = tables[9]
        }, [12 / scale, 8 / scale, 1], defines: isDiffuse ? ScreenSpaceLighting.DiffuseResolve : "")

        var covered: u32
        for light in Swag.makeSlice(cast([*] const Shading.F32x4, twins.swag[1].toSlice().buffer), guide.count)
        {
            covered += light.w > 0 ? 1 : 0
        }

        Swag.require((covered > 200) == (isCut[0] == 0 or hasProbes), Format.toString("% texels with light", covered))
    }
}
