#global internal

using Core

// Fills a texture of a light and its coverage: some texels have none, and a few are much brighter.
private func signalTexels(random: *Random.Generator, count: u64, isLight: bool)->Array!{Shading.F32x4}
{
    var result: #returntype
    for _ in count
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

// A still 3 by 3 neighborhood starts with 36 distinct taps, all on the half-resolution
// grid. As history builds, it returns to the compact axial and diagonal pattern.
#test
{
    var previous = 1.0_f32
    for age in 16_u32
    {
        let warmup = Shading.gatherWarmup(age)
        Swag.require(warmup <= previous and warmup >= 0)
        previous = warmup
        var seen: [17 * 17] bool
        for y in 3_s32
        {
            for x in 3_s32
            {
                let taps = Shading.stationaryGatherTaps([x, y], 1, warmup)
                Swag.require(taps.weight > 0)
                var at = taps.offset
                for _ in 4
                {
                    Swag.require((at.x & 1) == 0 and (at.y & 1) == 0)
                    if age == 0
                    {
                        let index = (at.y / 2 + 8) * 17 + at.x / 2 + 8
                        Swag.require(not seen[index])
                        seen[index] = true
                    }

                    at = [-at.y, at.x]
                }

                if age >= 14
                {
                    Swag.require(taps.offset.y == -12 and taps.offset.x == (((x ^ y) & 1) == 0 ? 0 : -12))
                }
            }
        }
    }
}

// The accumulation of each signal, at both resolutions, without a history, with one, after a cut, and right after an edit.
#test
{
    const Signals: [4] ShaderSources = [ScreenSpaceLighting.OcclusionTemporalShaders, ScreenSpaceLighting.ReflectionTemporalShaders, ScreenSpaceLighting.DiffuseTemporalShaders, ScreenSpaceLighting.GatherTemporalShaders]
    for kind in 22_u32
    {
        // Repeat the first two gather phases at rest on a newly initialized volume.
        let cold    = kind >= 20
        let signal  = cold ? 3_u32 : kind / 5
        let phase   = kind % 5
        let isLight = signal != 0
        let scale   = 1 + (kind + signal) % 2
        let scene   = ScreenScene.create(phase == 4, cold ? SceneCamera.Still : SceneCamera.Moved)
        let views:        [1] Shading.ScreenView = [scene.view]
        let isCut:        [1] f32 = [phase == 1 ? 1.0_f32 : 0]
        let guide   = guideOf(ref scene, scale)
        var random:       Random.Generator
        var states, hits: Array!{Shading.F32x4}
        for _ in scene.depth.count
        {
            states.add([random.nextF32(0, 64), isLight ? random.nextF32(0, 0.2) : random.nextF32() < 0.5 ? 0.0_f32 : 1.0_f32, random.nextF32(-1, 1), random.nextF32()])
        }

        for _ in guide.count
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

        var trial: StageTrial
        trial.add(views)
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, scene.depth.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, scene.normals.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, scene.motion.toSlice())
        trial.addTexture(ScreenScene.Width / scale, ScreenScene.Height / scale, .Rgba32Float, current.toSlice())
        trial.addTexture(ScreenScene.Width / scale, ScreenScene.Height / scale, .Rgba32Float, guide.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, history.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, scene.previous.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, states.toSlice())
        trial.addTexture(ScreenScene.Width / scale, ScreenScene.Height / scale, .Rgba32Float, hits.toSlice())
        trial.addTexture(1, 1, .R32Float, isCut)
        trial.addImage(ScreenScene.Width, ScreenScene.Height, .Rgba16Float)
        trial.addImage(ScreenScene.Width, ScreenScene.Height, signal == 3 ? .Rgba16Float : .Rg32Float)
        let push = Shading.TemporalPush{scale: scale, signalSize: [ScreenScene.Width / scale, ScreenScene.Height / scale], flags: phase == 0 ? 0 : 3, blend: 0.1, depthTolerance: 0.05, clipGamma: 1.25, probeAge: cold ? 0 : phase == 3 ? 10 : 100, editAge: phase == 3 ? 3 : 1000}
        trial.run!{Shading.TemporalPush}(Signals[signal], push, func(push: *Shading.TemporalPush, tables: [..] const u32)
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
        }, [signal == 3 ? 6_u32 : 12_u32, 8, 1])

        // Without a cut, some of the histories go on.
        var longest = 0.0_f32
        let words   = Swag.makeSlice(cast([*] const f32, trial.results[2].toSlice().buffer), trial.results[2].count / 4)
        for i in words.count / (signal == 3 ? 4_u64 : 2)
        {
            longest = Math.max(longest, words[i * (signal == 3 ? 4_u64 : 2)])
        }

        Swag.require((longest > 1.5) == (phase > 1), Format.toString("% frames at most for the signal %", longest, signal))
    }
}
