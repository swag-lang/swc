#global internal

using Core

// Fills a texture of a light and its coverage: some texels have none, and a few are much brighter.
private func signalTexels(random: *Random.Generator, count: u64, isLight: bool)->Array!{Shading.F32x4}
{
    var result: #returntype
    for count
    {
        if not isLight
        {
            result.add([random.nextF32(-1, 1), random.nextF32(-1, 1), random.nextF32(-1, 1), random.nextF32()])
            continue
        }

        let pick     = random.nextF32()
        let coverage = pick < 0.1 ? 0.0_f32 : pick < 0.4 ? random.nextF32() : 1.0_f32
        let power    = pick > 0.98 ? 20.0_f32 : 1.0_f32
        result.add([random.nextF32(0.4, 0.6) * power, random.nextF32(0.3, 0.5) * power, random.nextF32(0.2, 0.3), coverage])
    }

    return result
}

// The accumulation of each signal, at both resolutions, without a history, with one, after a cut, and right after an edit.
#test
{
    const Defines: [4] string = [ScreenSpaceLighting.OcclusionTemporal, ScreenSpaceLighting.ReflectionTemporal, ScreenSpaceLighting.DiffuseTemporal, ScreenSpaceLighting.GatherTemporal]
    for kind in 4 * 5_u32
    {
        let signal  = kind / 5
        let phase   = kind % 5
        let isLight = signal != 0
        let scale   = 1 + (kind + signal) % 2
        let scene   = ScreenScene.create(phase == 4)
        let views:        [1] Shading.ScreenView = [scene.view]
        let isCut:        [1] f32 = [phase == 1 ? 1.0_f32 : 0]
        let guide   = guideOf(ref scene, scale)
        var random:       Random.Generator
        var states, hits: Array!{Shading.F32x4}
        for scene.depth.count
        {
            states.add([random.nextF32(0, 64), isLight ? random.nextF32(0, 0.2) : random.nextF32() < 0.5 ? 0.0_f32 : 1.0_f32, random.nextF32(-1, 1), random.nextF32()])
        }

        for guide.count
        {
            hits.add([random.nextF32() < 0.2 ? random.nextF32(-3, 0) : random.nextF32(0.5, 3), 0, 0, 0])
        }

        // A surface whose reflection is not traced has a negative coverage.
        var current = signalTexels(ref random, guide.count, isLight)
        let history = signalTexels(ref random, scene.depth.count, isLight)
        for i in current.count where signal == 1 and i % 13 == 0
        {
            current[i].w = -1
        }

        var twins: ShaderTwins
        twins.tolerance = 1e-3
        twins.add(views)
        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, scene.depth.toSlice())
        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, scene.normals.toSlice())
        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, scene.motion.toSlice())
        twins.addTexture(ScreenScene.Width / scale, ScreenScene.Height / scale, .Rgba32Float, current.toSlice())
        twins.addTexture(ScreenScene.Width / scale, ScreenScene.Height / scale, .Rgba32Float, guide.toSlice())
        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, history.toSlice())
        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, scene.previous.toSlice())
        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, states.toSlice())
        twins.addTexture(ScreenScene.Width / scale, ScreenScene.Height / scale, .Rgba32Float, hits.toSlice())
        twins.addTexture(1, 1, .R32Float, isCut)
        twins.addImage(ScreenScene.Width, ScreenScene.Height, .Rgba16Float)
        twins.addImage(ScreenScene.Width, ScreenScene.Height, signal == 3 ? .Rgba16Float : .Rg32Float)
        let push = Shading.TemporalPush{scale: scale, signalSize: [ScreenScene.Width / scale, ScreenScene.Height / scale], flags: phase == 0 ? 0 : 3, blend: 0.1, depthTolerance: 0.05, clipGamma: 1.25, probeAge: phase == 3 ? 10 : 100, editAge: phase == 3 ? 3 : 1000}
        twins.compareScreen!{Shading.TemporalPush}("temporal.comp", ScreenSpaceLighting.TemporalSource, push, func(push: *Shading.TemporalPush, tables: [..] const u32)
        {
            push.view                = tables[0]
            push.depth               = tables[1]
            push.normals             = tables[2]
            push.motion              = tables[3]
            push.current             = tables[4]
            push.guide               = tables[5]
            push.history             = tables[6]
            push.previousDepth       = tables[7]
            push.previousLength      = tables[8]
            push.hitDistance         = tables[9]
            push.cut                 = tables[10]
            push.destination         = tables[11]
            push.historyLengthOutput = tables[12]
        }, [signal == 3 ? 6_u32 : 12_u32, 8, 1], defines: Defines[signal])

        // Without a cut, some of the histories go on.
        var longest = 0.0_f32
        let words   = Swag.makeSlice(cast([*] const f32, twins.swag[2].toSlice().buffer), twins.swag[2].count / 4)
        for i in words.count / (signal == 3 ? 4_u64 : 2)
        {
            longest = Math.max(longest, words[i * (signal == 3 ? 4_u64 : 2)])
        }

        Swag.require((longest > 1.5) == (phase > 1), Format.toString("% frames at most for the signal %", longest, signal))
    }
}
