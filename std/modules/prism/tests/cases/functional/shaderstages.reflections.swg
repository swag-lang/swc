#global internal

using Core

// The parameters of the traced reflections of these tests, for rays at a half resolution or not.
private func parametersOf(scale: u32)->Shading.ReflectionParameters
{
    return {raySize: [SceneWidth / scale, SceneHeight / scale],
            scale: scale,
            samples: 8,
            maxRoughness: 0.5,
            screenRoughness: 0.7,
            distance: 30,
            screenDistance: 10,
            screenThickness: 0.1,
            roughnessFade: 0.1,
            iterations: 64,
            minWeight: 0.1}
}

// The arguments of the indirect dispatch start from nothing.
#test
{
    var trial:  StageTrial
    let before: [4] u32 = [7, 8, 9, 10]
    trial.add(before)
    trial.run!{Shading.ReflectionClearPush}(TracedReflections.ClearShaders, {}, func(push: *Shading.ReflectionClearPush, tables: [..] const u32)
    {
        push.misses = tables[0]
    })

    let after = cast([*] const u32, trial.results[0].toSlice().buffer)
    Swag.require(after[0] == 0 and after[1] == 1 and after[2] == 1 and after[3] == 0)
}

// A pan can move a hit off the current screen before its history reaches an edge. Exchanging
// the two rasters must preserve the transfer to scene lighting, including a stationary camera.
#test
{
    let inside: Shading.F32x2 = [0.5, 0.5]
    let edge: Shading.F32x2 = [0.025, 0.5]
    let departing = Shading.reflectionHistoryCoverage(edge, inside)
    Swag.require(departing > 0 and departing < 1)
    Swag.require(departing == Shading.reflectionHistoryCoverage(inside, edge))
    Swag.require(departing == Shading.reflectionHistoryCoverage(edge, edge))
    Swag.require(Shading.reflectionHistoryCoverage([0, 0.5], inside) == 0)

    var parameters = Shading.ReflectionParameters{maxRoughness: 1, screenRoughness: 0.4}
    Swag.require(parameters.screenShare(0.25) == 1)
    Swag.require(Swag.abs(parameters.screenShare(0.35) - 0.5) < 1e-5)
    Swag.require(parameters.screenShare(0.4) == 0 and parameters.screenShare(0.55) == 0)
    parameters.maxRoughness = 0.25
    Swag.require(parameters.screenShare(0.39) == 1 and parameters.screenShare(0.41) == 0)
}

// Rays that the screen answers, and those that it leaves to the scene.
#test
{
    let device = openStageDevice()
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let nearest     = expect gpu.createSampler({magFilter: .Nearest, minFilter: .Nearest, addressU: .ClampToEdge, addressV: .ClampToEdge})
    let linear      = expect gpu.createSampler({magFilter: .Linear, minFilter: .Linear, addressU: .ClampToEdge, addressV: .ClampToEdge})
    let nearestSlot = (expect gpu.createSamplerDescriptor(nearest)).index
    let linearSlot  = (expect gpu.createSamplerDescriptor(linear)).index
    for kind in 6_u32
    {
        let scale   = 1 + kind % 2
        let layered = kind >= 4
        var scene   = ScreenScene.create(kind % 4 >= 2)
        scene.view.samplers.x = nearestSlot
        scene.view.samplers.y = linearSlot
        let views:      [1] Shading.ScreenView = [scene.view]
        let parameters: [1] Shading.ReflectionParameters = [parametersOf(scale)]
        let isCut:      [1] f32 = [0]
        let header:     [4] u32 = [0, 1, 1, 0]
        var lit:        Array!{Shading.F32x4}
        var list:       Array!{u32}
        for normal, i in scene.normals
        {
            if layered
            {
                // Offset the last raster by a quarter pixel so one filter footprint spans red and blue layers.
                let accepted = (i % SceneWidth) % 4 < 2
                let jitter   = (scene.view.jitter.zw - scene.view.jitter.xy) * 0.5
                let red      = accepted ? 1.0_f32 : 0
                scene.previous[i] = accepted ? 2 : 4
                scene.motion[i]   = [jitter.x + 0.25 / SceneWidth, jitter.y, 1, 0]
                lit.add([red, 0, 1 - red, 1 - red])
            }
            else
            {
                lit.add([normal.x, 0.5, normal.y, i % 50 == 0 ? 1.0_f32 : 0])
            }
        }

        list.add(header)
        let cells = cast(u64, SceneWidth / scale) * (SceneHeight / scale)
        list.resize(Shading.ReflectionMissOffset + cells)
        var trial: StageTrial
        trial.device = device
        trial.add(views)
        trial.add(parameters)
        trial.add(list.toSlice())
        trial.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
        trial.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.normals.toSlice())
        trial.addLevels(ScreenScene.PyramidWidth, ScreenScene.PyramidHeight, 6, .Rgba32Float, pyramidOf(ref scene, 6).toSlice())
        trial.addTexture(SceneWidth, SceneHeight, .Rgba32Float, lit.toSlice())
        trial.addTexture(SceneWidth, SceneHeight, .R32Float, scene.previous.toSlice())
        trial.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.motion.toSlice())
        trial.addTexture(1, 1, .R32Float, isCut)
        trial.addImage(SceneWidth / scale, SceneHeight / scale, .Rgba32Float)
        trial.addImage(SceneWidth / scale, SceneHeight / scale, .Rgba16Float)
        trial.run!{Shading.ReflectionScreenPush}(TracedReflections.ScreenShaders, {}, func(push: *Shading.ReflectionScreenPush, tables: [..] const u32)
        {
            push.view          = tables[0]
            push.parameters    = tables[1]
            push.misses        = tables[2]
            push.depth         = tables[3]
            push.normals       = tables[4]
            push.hzb           = tables[5]
            push.lit           = tables[6]
            push.previousDepth = tables[7]
            push.motion        = tables[8]
            push.cut           = tables[9]
            push.rays          = tables[10]
            push.radiance      = tables[11]
        }, [12 / scale, 8 / scale, 1])

        // Some rays hit in the screen, and some go to the scene. The compact list
        // selects each scene ray once, with its unit direction stored at the same cell.
        let words = cast([*] const u32, trial.results[2].toSlice().buffer)
        let count = words[3]
        let rays  = Swag.makeSlice(cast([*] const Shading.F32x4, trial.results[3].toSlice().buffer), cells)
        var seen: Array!{bool}
        seen.resize(cells)
        Swag.require(count <= cells)
        for i in count
        {
            let cell = words[Shading.ReflectionMissOffset + i]
            Swag.require(cell < cells and not seen[cell])
            seen[cell] = true
            let ray = rays[cell]
            Swag.require(ray.w == 0 and Math.abs(Swag.vecDot(ray.xyz, ray.xyz) - 1) < 1e-3)
        }

        var hits: u32
        var clean  = true
        let colors = cast([*] const Shading.F32x4, trial.results[4].toSlice().buffer)
        for ray, i in rays where ray.w == 1
        {
            hits += 1
            if layered
            {
                let color = colors[i]
                clean = clean and color.x == 1 and color.z == 0 and color.w == 1
            }
        }

        Swag.check(clean, "the rejected blue layer affected the reflected light or its history")
        Swag.require(count > 50 and hits > 10, Format.toString("% rays for the scene, % hits", count, hits))
    }
}

// The light of the lobes, from hits, misses and texels without a ray, then its last pass on every pixel.
#test
{
    for kind in 4_u32
    {
        let scale = 1 + kind % 2
        let scene = ScreenScene.create(kind >= 2)
        let views:       [1] Shading.ScreenView = [scene.view]
        let parameters:  [1] Shading.ReflectionParameters = [parametersOf(scale)]
        let guide = guideOf(ref scene, scale)
        var random:      Random.Generator
        var rays, light: Array!{Shading.F32x4}
        for i in guide.count
        {
            let pick = random.nextF32()
            var ray: Shading.F32x4 = [random.nextF32(-3, 3), random.nextF32(0, 3), random.nextF32(-3, 3), 1]
            if pick < 0.3
            {
                let direction = Shading.normalize(ray.xyz)
                ray = [direction.x, direction.y, direction.z, 0]
            }
            else if pick < 0.4
            {
                ray = [0, 0, 0, pick < 0.35 ? -1.0_f32 : -2.0_f32]
            }

            rays.add(ray)
            light.add([random.nextF32(), i % 40 == 0 ? 500.0_f32 : random.nextF32(), 0.3, i % 7 == 0 ? 0.0_f32 : 1])
        }

        var trial: StageTrial
        trial.add(views)
        trial.add(parameters)
        trial.addTexture(SceneWidth / scale, SceneHeight / scale, .Rgba32Float, guide.toSlice())
        trial.addTexture(SceneWidth / scale, SceneHeight / scale, .Rgba32Float, rays.toSlice())
        trial.addTexture(SceneWidth / scale, SceneHeight / scale, .Rgba32Float, light.toSlice())
        trial.addImage(SceneWidth / scale, SceneHeight / scale, .Rgba16Float)
        trial.addImage(SceneWidth / scale, SceneHeight / scale, .R32Float)
        trial.run!{Shading.TracedReflectionResolvePush}(TracedReflections.ResolveShaders, {}, func(push: *Shading.TracedReflectionResolvePush, tables: [..] const u32)
        {
            push.view        = tables[0]
            push.parameters  = tables[1]
            push.guide       = tables[2]
            push.rays        = tables[3]
            push.radiance    = tables[4]
            push.destination = tables[5]
            push.hitDistance = tables[6]
        }, [12 / scale, 8 / scale, 1])

        var signal: Array!{Shading.F32x4}
        for _ in scene.depth
        {
            signal.add([random.nextF32(), random.nextF32(), random.nextF32(), random.nextF32(-0.2, 1)])
        }

        var composed: StageTrial
        composed.add(views)
        composed.add(parameters)
        composed.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
        composed.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.normals.toSlice())
        composed.addTexture(SceneWidth, SceneHeight, .Rgba32Float, signal.toSlice())
        composed.addImage(SceneWidth, SceneHeight, .Rgba16Float)
        composed.run!{Shading.ReflectionComposePush}(TracedReflections.ComposeShaders, {}, func(push: *Shading.ReflectionComposePush, tables: [..] const u32)
        {
            push.view       = tables[0]
            push.parameters = tables[1]
            push.depth      = tables[2]
            push.normals    = tables[3]
            push.signal     = tables[4]
            push.composed   = tables[5]
        }, [12, 8, 1])
    }
}

// The two filters of the reflections on glass, on two panes, of which one is folded, and a hole.
#test
{
    const Width  = 40_u32
    const Height = 24_u32
    var random:     Random.Generator
    var samples, motion, previous: Array!{Shading.F32x4}
    var placements: Array!{f32}
    for y in Height
    {
        for x in Width
        {
            let isRight = x >= 22
            let pane    = cast #bit (f32, isRight ? 0x3F00_0002_u32 : 0x3F00_0001_u32)
            let depth   = isRight ? 6.0_f32 : 1 / (0.2 + 0.004 * cast(f32, x) + (y > 15 ? 0.03 * cast(f32, y - 15) : 0.0_f32))
            let isHole  = x > 8 and x < 13 and y > 4 and y < 9
            let isEmpty = random.nextF32() < 0.1
            let light: Shading.F32x3 = [random.nextF32(), random.nextF32(), random.nextF32()]
            let guide   = cast #bit (f32, Gpu.SoftGpu.Image.packHalf2x16({depth, -1.9}))
            samples.add(isHole ? cast(Shading.F32x4, [1, 1, 1, 2]) : cast(Shading.F32x4, [isEmpty ? -1.0_f32 : light.x, light.y, light.z, -depth]))
            motion.add([1.3, -0.4, depth, isHole ? 0.0_f32 : pane])
            previous.add([light.z, light.x, light.y, isHole ? 1.0_f32 : guide])
            placements.add(isHole ? 0.0_f32 : pane)
        }
    }

    for checkTarget in 2_u32
    {
        var history: StageTrial
        history.addTexture(Width, Height, .Rgba32Float, samples.toSlice())
        history.addTexture(Width, Height, .Rgba32Float, motion.toSlice())
        history.addTexture(Width, Height, .Rgba32Float, previous.toSlice())
        history.addTexture(Width, Height, .R32Float, placements.toSlice())
        history.addImage(Width, Height, .Rgba32Float)
        history.addImage(Width, Height, .R32Float)
        history.run!{Shading.GlassHistoryPush}(GlassReflectionPass.HistoryShaders, {origin: 0x0001_0002, previousOrigin: 0x0002_0001, checkTarget: checkTarget}, func(push: *Shading.GlassHistoryPush, tables: [..] const u32)
        {
            push.samples            = tables[0]
            push.motion             = tables[1]
            push.previous           = tables[2]
            push.previousPlacements = tables[3]
            push.destination        = tables[4]
            push.placements         = tables[5]
        }, [5, 3, 1])
    }

    var spatial: StageTrial
    spatial.addTexture(Width, Height, .Rgba32Float, previous.toSlice())
    spatial.addTexture(Width, Height, .R32Float, placements.toSlice())
    spatial.addImage(Width, Height, .Rgba16Float)
    spatial.addImage(Width, Height, .R32Float)
    spatial.run!{Shading.GlassSpatialPush}(GlassReflectionPass.SpatialShaders, {}, func(push: *Shading.GlassSpatialPush, tables: [..] const u32)
    {
        push.samples     = tables[0]
        push.placements  = tables[1]
        push.destination = tables[2]
        push.depth       = tables[3]
    }, [5, 3, 1])
}

// Probes with the same reflected energy can trade a local light for the sky without drawing a dark band.
#test
{
    const Stage = #run stageOver("sampleProbeHandoff", [SwagCommon, SwagProbes], """
        struct HandoffPush
        {
            volume: u32
            data: u32
            result: u32
        }

        #[Swag.Shader.Compute(1)]
        func sampleProbeHandoff(push: HandoffPush)
        {
            let field = ProbeField{volume: push.volume, data: push.data}
            let light = field.gather({position: [0.5, 0.5, 0.5], normal: [0, 1, 0], diffuse: [0, 1, 0], specular: [0, 1, 0],
                                      hasDiffuse: true, hasSpecular: true, hasLocal: true, hasDiffuseSky: true})
            let result = writableAt!{F32x4}(push.result)
            result[0] = withAlpha(light.specular, light.coverage)
            result[1] = light.sky
            result[2] = withAlpha(light.diffuseSky, light.displayGain)
        }
        """)

    let volume = ProbeVolume{counts: [2, 2, 2], storageCounts: [2, 2, 2], cascadeCount: 1, baseSpacing: 1,
                             spacing: [1, 0, 0, 0], raysPerProbe: 64, rayBudget: 512, atlasColumns: 4}
    var constants: [1] Shading.ProbeConstants
    volume.fillConstants(ref constants[0], {}, 1)
    var probes: [8 * Shading.ProbeDataTexels] Shading.U32x4
    for index in 8_u32
    {
        let at   = index * Shading.ProbeDataTexels
        let grid = Shading.probeCoordinate(index, [2, 2, 2])
        probes[at]     = [0, 0, 0, Shading.ProbeActive]
        probes[at + 1] = [grid.x, grid.y, grid.z, 8]
    }

    const Texels = ProbeVolume.IrradianceTexels
    let size     = volume.atlasSize(Texels)
    let rows     = constants[0].tiles.y
    let skyRow   = rows * (Texels * 3 + 4)
    let localRow = rows * (Texels * 2 + 2)
    let distance: [1] Shading.F32x4 = [[4, 16, 0, 0]]
    let energy: Shading.F32x3 = [1, 2, 4]
    for test in 4_u32
    {
        // All sky, all local, or adjacent columns that see different sources, with and without a display gain.
        let source = Math.min(test, 2)
        let gain   = test == 3 ? 0.25_f32 : 1.0_f32
        constants[0].params.z = gain
        var atlas: Array!{Shading.F32x4}
        for y in size.height
        {
            for x in size.width
            {
                let fromSky = source == 0 or source == 2 and (x / (Texels + 2)) % 2 == 1
                let diffuse = y < rows * (Texels + 2)
                let lit = diffuse or (fromSky ? y >= skyRow : y >= localRow and y < skyRow)
                atlas.add(lit ? cast(Shading.F32x4, [energy.x, energy.y, energy.z, fromSky ? 1.0_f32 : 0.0_f32]) : cast(Shading.F32x4, [0, 0, 0, 0]))
            }
        }

        var trial: StageTrial
        trial.add(constants)
        trial.add(probes)
        trial.addEmpty(3 * #sizeof(Shading.F32x4))
        trial.addTexture(size.width, size.height, .Rgba32Float, atlas.toSlice())
        trial.addTexture(1, 1, .Rgba32Float, distance)
        for table, index in [3_u32, 4, 5, 1]
        {
            trial.links.add({0, cast(u32, ProbeScene.Atlases + index), table})
        }

        trial.run!{#type [3] u32}({compute: Stage, name: "test.probeHandoff"}, [0, 0, 0], func(push, tables)
        {
            deref push = [tables[0], tables[1], tables[2]]
        })
        let result = cast([*] const Shading.F32x4, trial.results[2].toSlice().buffer)
        let openness = source == 0 ? 1.0_f32 : (source == 1 ? 0.0_f32 : 0.5_f32)
        for channel in 3_u32
        {
            Swag.check(Math.abs(result[0][channel] - energy[channel] * gain * (1 - openness)) < 0.002,
                       Format.toString("local reflection for source % channel %: %", source, channel, result[0][channel]))
            Swag.check(Math.abs(result[1][channel] - energy[channel] * gain * openness) < 0.002,
                       Format.toString("sky reflection for source % channel %: %", source, channel, result[1][channel]))
            Swag.check(Math.abs(result[2][channel] - energy[channel] * openness) < 0.002,
                       Format.toString("diffuse sky for source % channel %: %", source, channel, result[2][channel]))
        }

        Swag.require(Math.abs(result[0].w - 1) < 0.002 and Math.abs(result[1].w - openness) < 0.002)
        Swag.require(result[2].w == gain)
    }
}
