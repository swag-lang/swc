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

private func runTemporal(trial: *StageTrial, shaders: ShaderSources, push: Shading.TemporalPush, groups: [3] u32)
{
    trial.run!{Shading.TemporalPush}(shaders, push, func(push: *Shading.TemporalPush, tables: [..] const u32)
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
    }, groups)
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
        let stateChannels = signal == 3 ? 4_u64 : 2
        trial.addImage(ScreenScene.Width, ScreenScene.Height, stateChannels == 4 ? .Rgba16Float : .Rg32Float)
        let push = Shading.TemporalPush{scale: scale, signalSize: [ScreenScene.Width / scale, ScreenScene.Height / scale], flags: phase == 0 ? 0 : 3, blend: 0.1, depthTolerance: 0.05, clipGamma: 1.25, probeAge: cold ? 0 : phase == 3 ? 10 : 100, editAge: phase == 3 ? 3 : 1000}
        runTemporal(ref trial, Signals[signal], push, [signal == 3 ? 6_u32 : 12_u32, 8, 1])

        // Without a cut, some of the histories go on.
        var longest = 0.0_f32
        let words   = Swag.makeSlice(cast([*] const f32, trial.results[2].toSlice().buffer), trial.results[2].count / 4)
        for i in words.count / stateChannels
        {
            longest = Math.max(longest, words[i * stateChannels])
        }

        Swag.require((longest > 1.5) == (phase > 1), Format.toString("% frames at most for the signal %", longest, signal))
    }
}

// The light that a surface mirrors averages as many frames as the light that it receives, and starts from the frame after a cut.
#test
{
    const Scale = 2_u32
    var scene = ScreenScene.create(camera: .Still)
    let normal = Shading.encodeOctahedral([0, 1, 0])
    let depth  = scene.view.linearDepth(0.95)
    for i in scene.depth.count
    {
        scene.depth[i]    = 0.95
        scene.normals[i]  = [normal.x, normal.y, 0.6, 1]
        scene.motion[i]   = [0, 0, Swag.log2(depth), 0]
        scene.previous[i] = depth
    }

    let guide = guideOf(ref scene, Scale)
    let views: [1] Shading.ScreenView = [scene.view]
    var current, history, states, mirrored, before: Array!{Shading.F32x4}
    for _ in guide.count
    {
        current.add([0.5, 0.5, 0.5, 1])
        mirrored.add([0.2, 0.2, 0.2, 1])
    }

    for _ in scene.depth.count
    {
        history.add([0.5, 0.5, 0.5, 1])
        before.add([0.5, 0.5, 0.5, 1])
        states.add([9, 0, 0, 0])
    }

    for isCut in [0.0_f32, 1.0]
    {
        var trial: StageTrial
        trial.add(views)
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, scene.depth.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, scene.normals.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, scene.motion.toSlice())
        trial.addTexture(ScreenScene.Width / Scale, ScreenScene.Height / Scale, .Rgba32Float, current.toSlice())
        trial.addTexture(ScreenScene.Width / Scale, ScreenScene.Height / Scale, .Rgba32Float, guide.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, history.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, scene.previous.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, states.toSlice())
        trial.addTexture(1, 1, .R32Float, [isCut])
        trial.addTexture(ScreenScene.Width / Scale, ScreenScene.Height / Scale, .Rgba32Float, mirrored.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, before.toSlice())
        for _ in 3
        {
            trial.addImage(ScreenScene.Width, ScreenScene.Height, .Rgba16Float)
        }

        let push = Shading.TemporalPush{scale: Scale, signalSize: [ScreenScene.Width / Scale, ScreenScene.Height / Scale], flags: 3, blend: 0.1, depthTolerance: 0.05, clipGamma: 1.25, probeAge: 100, editAge: 1000}
        trial.run!{Shading.TemporalPush}(ScreenSpaceLighting.GatherTemporalShaders, push, func(push: *Shading.TemporalPush, tables: [..] const u32)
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
            push.cut                 = tables[9]
            push.mirrored            = tables[10]
            push.previousMirrored    = tables[11]
            push.destination         = tables[12]
            push.historyLengthOutput = tables[13]
            push.mirroredOutput      = tables[14]
        }, [6, 8, 1])

        const Floor = 58 * ScreenScene.Width + 22
        let image    = cast([*] const Shading.F32x4, trial.results[3].toSlice().buffer)
        let expected = isCut > 0 ? 0.2_f32 : 0.47
        Swag.require(Math.abs(image[Floor].x - expected) < 0.005, Format.toString("% instead of %", image[Floor].x, expected))
    }
}

// With no reactive hits left, a dark raw signal should quickly replace a display's light in a broad reflection.
// The same raw sample should leave a long history in place when the reflected surfaces have no reactive history.
#test
{
    const Scale = 2_u32
    var scene = ScreenScene.create(camera: .Still)
    let normal = Shading.encodeOctahedral([0, 1, 0])
    let depth  = scene.view.linearDepth(0.95)
    for i in scene.depth.count
    {
        scene.depth[i]    = 0.95
        scene.normals[i]  = [normal.x, normal.y, 0.6, 1]
        scene.motion[i]   = [0, 0, Swag.log2(depth), 0]
        scene.previous[i] = depth
    }

    let guide = guideOf(ref scene, Scale)
    let views: [1] Shading.ScreenView = [scene.view]
    var current, hits, history: Array!{Shading.F32x4}
    for _ in guide.count
    {
        current.add([0.02, 0.02, 0.02, 1])
        hits.add([3, 0, 0, 0])
    }

    for _ in scene.depth.count
    {
        history.add([0.5, 0.5, 0.5, 1])
    }

    // Values above one encode reactive support, with 2.3 representing a share of 0.65.
    for historyChange in [0.0_f32, 2.3]
    {
        var states: Array!{Shading.F32x4}
        for _ in scene.depth.count
        {
            states.add([32, historyChange, 0, 0])
        }

        var trial: StageTrial
        trial.add(views)
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, scene.depth.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, scene.normals.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, scene.motion.toSlice())
        trial.addTexture(ScreenScene.Width / Scale, ScreenScene.Height / Scale, .Rgba32Float, current.toSlice())
        trial.addTexture(ScreenScene.Width / Scale, ScreenScene.Height / Scale, .Rgba32Float, guide.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, history.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, scene.previous.toSlice())
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, states.toSlice())
        trial.addTexture(ScreenScene.Width / Scale, ScreenScene.Height / Scale, .Rgba32Float, hits.toSlice())
        trial.addTexture(1, 1, .R32Float, [0.0_f32])
        trial.addImage(ScreenScene.Width, ScreenScene.Height, .Rgba16Float)
        trial.addImage(ScreenScene.Width, ScreenScene.Height, .Rg32Float)
        let push = Shading.TemporalPush{scale: Scale, signalSize: [ScreenScene.Width / Scale, ScreenScene.Height / Scale], flags: 3, blend: 0.1, depthTolerance: 0.05, clipGamma: 1.25, editAge: 1000}
        runTemporal(ref trial, ScreenSpaceLighting.ReflectionTemporalShaders, push, [12, 8, 1])

        const Floor = 58 * ScreenScene.Width + 22
        let image   = cast([*] const f32, trial.results[1].toSlice().buffer)
        let state   = cast([*] const f32, trial.results[2].toSlice().buffer)
        if historyChange > 1
        {
            Swag.check(image[Floor * 4] < 0.05 and state[Floor * 2] < 2)
        }
        else
        {
            Swag.check(image[Floor * 4] > 0.4 and state[Floor * 2] > 24)
        }
    }
}
