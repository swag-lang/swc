#global private

using Core, Core.Math

private const Columns = 12_u32     // Of eight pixels by eight.
private const Rows    = 8_u32
private const Slices  = 24_u32
private const Far     = 12.0_f32
private const Cells   = Columns * Rows * Slices

struct AuthoredFogPush
{
    image: u32
}

#[Swag.Shader.Compute(4)]
func authoredFogColors(push: AuthoredFogPush)
{
    using Shading
    let index    = Swag.Shader.globalInvocationId().x
    let distances: [4] f32 = [2, 4, 4, 8]
    let distance = distances[index]
    let tail     = FogTail{profile: [0.2, 0, 0, 0], extra: [0, 0, 1, 20], radiance: [0, 0.75, 0, 4],
                           ambient: [0, 0, 0.25, 3], lights: [0, 0, FogAuthoredInscattering, 0]}
    let ray: F32x3 = index == 2 ? [0, 0, -1] : [0, 0, 1]
    var medium     = withAlpha(splat3(0), Swag.exp(-0.2 * Swag.min(distance, 4)))
    if distance > 4
    {
        medium = tail.extend(medium, ray * 4, ray, distance - 4, 4)
    }

    let light = tail.scatterAuthored(medium, splat3(0), ray, distance)
    Swag.Shader.store(imageAt!{.Rgba16F}(push.image), [cast(s32, index), 0], light)
}

#test
{
    var trial: StageTrial
    trial.addImage(4, 1, .Rgba16Float)
    trial.run!{AuthoredFogPush}({compute: Swag.shaderOf(authoredFogColors)}, {}, func(push: *AuthoredFogPush, tables: [..] const u32)
    {
        push.image = tables[0]
    })

    let pixels = cast([*] const Vector4, trial.results[0].storage())
    for distance, index in [2.0_f32, 4, 4, 8]
    {
        let passes = Math.exp(-0.2 * distance)
        let toward = index == 1 or index == 3
        let green  = toward ? 0.75 * (1 - Math.exp(-0.2 * (distance - 3))) : 0
        let wanted = Vector4{0, green, 0.25 * (1 - passes), passes}
        Swag.require((pixels[index] - wanted).length() < 0.001)
    }
}

// Finds how deep the columns are seen, with their neighbors or not.
#test
{
    for isOrthographic in [false, true]
    {
        let scene = ScreenScene.create(isOrthographic)
        let views: [1] Shading.ScreenView = [scene.view]
        var trial: StageTrial
        trial.add(views)
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, scene.depth.toSlice())
        trial.addImage(Columns, Rows, .R32Float)
        trial.run!{Shading.FogColumnPush}(fogShaders(FogTilePipeline), {columns: [Columns, Rows], size: [ScreenScene.Width, ScreenScene.Height], far: Far}, func(push: *Shading.FogColumnPush, tables: [..] const u32)
        {
            push.view        = tables[0]
            push.depth       = tables[1]
            push.destination = tables[2]
        }, [Columns, Rows, 1])

        var dilated: StageTrial
        dilated.addTexture(Columns, Rows, .R32Float, trial.results[1].toSlice())
        dilated.addImage(Columns, Rows, .R32Float)
        dilated.run!{Shading.FogReachPush}(fogShaders(FogReachPipeline), {size: [Columns, Rows]}, func(push: *Shading.FogReachPush, tables: [..] const u32)
        {
            push.source      = tables[0]
            push.destination = tables[1]
        }, [2, 1, 1])
    }
}

private func columnDepths(scene: *const ScreenScene)->Array!{f32}
{
    var result: Array!{f32}
    for y in Rows
    {
        for x in Columns
        {
            var depth: f32
            for i in 64_u32
            {
                let stored = scene.depth[(y * 8 + i / 8) * ScreenScene.Width + x * 8 + i % 8]
                depth = Swag.max(depth, stored < 1 ? Swag.min(scene.view.linearDepth(stored), Far) : Far)
            }

            result.add(depth)
        }
    }

    return result
}

// What lights the cells in a run.
struct FogRun
{
    variant:        u64 = FogInjectPipeline
    isOrthographic: bool
    hasPages:       bool
    hasHistory:     bool
    hasDensity:     bool     // The entry that marks the pages found the extinction.
    hasProbes:      bool
    noise:          f32
    skyShare:       f32
    lamp:           f32     // Light that the light data does not have.
    flags:          u32
}

// Lights the cells with every kind of light and of shadow, and marks the pages that they read.
#test
{
    let runs = [FogRun{flags: Shading.FogLightData, skyShare: 0.7, lamp: 0.5},
                FogRun{flags: Shading.FogLightData | Shading.FogLightShadows | Shading.FogLocalShadows, noise: 0.6, hasProbes: true, hasHistory: true},
                FogRun{flags: Shading.FogLightData | Shading.FogLightShadows | Shading.FogVirtualShadows, hasPages: true, noise: 0.3},
                FogRun{variant: FogCachedInjectPipeline, flags: Shading.FogLightData | Shading.FogLightShadows | Shading.FogVirtualShadows, hasPages: true, hasDensity: true, hasProbes: true, hasHistory: true},
                FogRun{isOrthographic: true, flags: Shading.FogLightData |
                       Shading.FogLightShadows |
                       Shading.FogLocalShadows |
                       Shading.FogVirtualShadows, hasPages: true, hasProbes: true, skyShare: 1, lamp: 1},
                FogRun{variant: FogMarkPipeline, flags: Shading.FogLightData | Shading.FogVirtualShadows, hasPages: true, noise: 0.5},
                FogRun{variant: FogCachedMarkPipeline, isOrthographic: true, flags: Shading.FogLightData | Shading.FogVirtualShadows, hasPages: true}]
    for run in runs
    {
        let onlyMarks       = run.variant == FogMarkPipeline or run.variant == FogCachedMarkPipeline
        var scene           = ScreenScene.create(run.isOrthographic)
        let probes          = ProbeScene.create(false, isCentered: true)
        var pages           = LightPages.create(ref scene.view)
        var random: Random.Generator
        let bounds: [2] f32 = [0.13, 11]
        scene.view.samplers.z = cast #bit (u32, bounds[0])
        scene.view.samplers.w = cast #bit (u32, bounds[1])
        pages.addLocals(run.hasPages)
        let constants: [1] Shading.ProbeConstants     = [probes.constant]
        let views:     [1] Shading.ScreenView = [scene.view]
        let shapes = [Shading.FogShape{[1, 0, 0, 0.5], [0, 1, 0, -0.5], [0, 0, 1, 0], 0.4, 0.5, 0},
                      Shading.FogShape{[0.7, 0.2, 0, -0.5], [-0.2, 0.7, 0, 0], [0, 0, 0.8, 0.3], 0.8, 0.9, 1}]

        var trial: StageTrial
        trial.add(views)
        trial.add(pages.texels.toSlice())
        trial.addEmpty(LightPages.MarkWords * 4)
        trial.add(constants)
        trial.add(probes.data.toSlice())
        trial.add(shapes)
        let depths = columnDepths(ref scene)
        trial.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, scene.depth.toSlice())
        trial.addTexture(Columns, Rows, .R32Float, depths.toSlice())
        var atlas: Array!{f32}
        for _ in 64 * 64
        {
            atlas.add(random.nextF32(0.6, 1))
        }

        trial.addTexture(64, 64, .R32Float, atlas.toSlice())
        var pool: Array!{f32}
        for _ in LightPages.PoolTexels * LightPages.PoolTexels
        {
            pool.add(random.nextF32(0.3, 0.8))
        }

        trial.addTexture(LightPages.PoolTexels, LightPages.PoolTexels, .R32Float, pool.toSlice())
        let sky: [1] Shading.F32x4 = [[0.5, 0.8, 1.2, 0]]
        trial.addTexture(1, 1, .Rgba32Float, sky)
        probes.addAtlases(ref trial, ref random)
        var history: Array!{Shading.F32x4}
        var density: Array!{f32}
        for i in Cells
        {
            history.add([random.nextF32(0, 0.01), random.nextF32(0, 0.01), random.nextF32(0, 0.01), i % 7 == 0 ? -1.0_f32 : random.nextF32()])
            density.add(random.nextF32(0, 0.3))
        }

        trial.addVolume(Columns, Rows, Slices, .Rgba32Float, history.toSlice())
        trial.addVolume(Columns, Rows, Slices, .R32Float, density.toSlice())
        trial.addVolumeImage(Columns, Rows, Slices, onlyMarks ? .R32Float : .Rgba16Float)
        for table, i in [11_u32, 12, 16, 4]
        {
            trial.links.add({3, cast(u32, ProbeScene.Atlases + i), table})
        }

        // The pool and the marks, which the records name.
        if run.hasPages
        {
            for light in LightPages.Lights
            {
                let record = pages.header().directional[light].w * 4
                trial.links.add({1, record + cast(u32, #offsetof(Shading.PagedShadow.pool) / 4), 9})
                trial.links.add({1, record + cast(u32, #offsetof(Shading.PagedShadow.marks) / 4), 2})
            }
        }

        let flags = run.flags |
                    (run.hasHistory ? Shading.FogHistory : 0) |
                    (run.hasDensity ? Shading.FogPagesMarked : 0) |
                    (4 << 8)
        let push = Shading.FogLightPush{size: Columns | (Rows << 16), slices: Slices | (2 << 16), medium: [0.12, 0.5, 0.4, 0.6], toward: [0.4, 0.7, 0.2], far: Far,
                                        illuminance: [run.lamp, run.lamp * 0.5, run.lamp], noise: run.noise, skyShare: run.skyShare, albedo: 0.9, blend: 0.1,
                                        flags: flags, wind: [0.3, 0.1, -0.2], probeShare: run.hasProbes ? 0.8 : 0}
        trial.run!{Shading.FogLightPush}(fogShaders(run.variant), push, func|onlyMarks, run|(push: *Shading.FogLightPush, tables: [..] const u32)
        {
            push.view        = tables[0]
            push.lights      = tables[1]
            push.probes      = run.hasProbes ? tables[3] : 0
            push.volumes     = run.hasDensity ? tables[14] : tables[5]
            push.depth       = tables[6]
            push.reach       = tables[7]
            push.atlas       = tables[8]
            push.irradiance  = tables[10]
            push.history     = onlyMarks ? tables[15] : tables[13]
            push.destination = onlyMarks ? tables[2] : tables[15]
        }, [2, 1, Slices])

        // The cells have their light, and mark pages in the entry that finds them first.
        var marks: u32
        for word in Swag.makeSlice(cast([*] const u32, trial.results[2].toSlice().buffer), LightPages.MarkWords)
        {
            marks += Swag.countOnes(word)
        }

        Swag.require((marks > 5) == (run.hasPages and not run.hasDensity), Format.toString("the cells mark % pages", marks))
        if not onlyMarks
        {
            var lit, dark: u32
            for cell in Swag.makeSlice(cast([*] const Shading.F32x4, trial.results[6].toSlice().buffer), Cells)
            {
                lit  += cell.x > 1e-6 ? 1 : 0
                dark += cell.w < 0 ? 1 : 0
            }

            Swag.require(lit > Cells / 4 and dark > Cells / 20, Format.toString("% cells have light, % are not seen", lit, dark))
        }
    }
}

// Adds up the cells of the columns.
#test
{
    for variant in [FogIntegratePipeline, FogCachedIntegratePipeline]
    {
        let scene = ScreenScene.create(variant == FogIntegratePipeline)
        let views:  [1] Shading.ScreenView = [scene.view]
        var random: Random.Generator
        var cells:  Array!{Shading.F32x4}
        for i in Cells
        {
            cells.add([random.nextF32(0, 0.01), random.nextF32(0, 0.02), random.nextF32(0, 0.01), i % 5 == 0 ? 1e-5_f32 : random.nextF32(0, 0.4)])
        }

        let depths = columnDepths(ref scene)
        var trial:  StageTrial
        trial.add(views)
        trial.addVolume(Columns, Rows, Slices, .Rgba32Float, cells.toSlice())
        trial.addTexture(Columns, Rows, .R32Float, depths.toSlice())
        trial.addVolumeImage(Columns, Rows, Slices, .Rgba16Float)
        trial.run!{Shading.FogIntegratePush}(fogShaders(variant), {slices: Slices, size: [Columns, Rows], far: Far}, func(push: *Shading.FogIntegratePush, tables: [..] const u32)
        {
            push.view        = tables[0]
            push.source      = tables[1]
            push.reach       = tables[2]
            push.destination = tables[3]
        }, [2, 1, 1])
    }
}

// Composes the fog over the surfaces, and past the end of its volume to the horizon.
#test
{
    for isOrthographic in [false, true]
    {
        var scene = ScreenScene.create(isOrthographic)
        var pages = LightPages.create(ref scene.view)
        let views:  [1] Shading.ScreenView = [scene.view]
        var random: Random.Generator
        var cells:  Array!{Shading.F32x4}
        for _ in Cells
        {
            cells.add([random.nextF32(0, 0.004), random.nextF32(0, 0.002), random.nextF32(0, 0.003), random.nextF32(0.3, 1)])
        }

        // The end of the volume is inside the scene, then behind everything that it holds.
        for far in [4.0_f32, 30]
        {
            var trial: StageTrial
            trial.add(views)
            trial.add(pages.texels.toSlice())
            trial.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, scene.depth.toSlice())
            let sky: [1] Shading.F32x4 = [[0.5, 0.8, 1.2, 0]]
            trial.addTexture(1, 1, .Rgba32Float, sky)
            trial.addVolume(Columns, Rows, Slices, .Rgba32Float, cells.toSlice())
            let push = Shading.FogComposePush{slices: Slices, size: [ScreenScene.Width, ScreenScene.Height], far: far, exposure: 1.3, medium: [0.12, 0.5, 0.4, 0.6], extra: [0.4, 0.8, 0.45, 60],
                                              extraRadiance: [0.2, 0.3, 0.1, 0], ambient: [0, 0.7, 0.5, 0], lights: [0, 0, 1, 0]}
            trial.draw!{Shading.FogComposePush}({desc: ScreenSpaceLighting.fogComposeDesc(), width: ScreenScene.Width, height: ScreenScene.Height}, push, func(push, tables)
            {
                push.view      = tables[0]
                push.lights.x  = tables[1]
                push.depth     = tables[2]
                push.ambient.x = cast #bit (f32, tables[3])
                push.fog       = tables[4]
            })
        }
    }
}

// Equal light above and below a point in fog produces mirrored results. A wall can still hide either layer.
#test
{
    const Stage = #run testStage("sampleFogProbes", """
        struct FogProbePush
        {
            volume, data, result: u32
        }

        #[Swag.Shader.Compute(3)]
        func sampleFogProbes(push: FogProbePush)
        {
            let field = ProbeField{volume: push.volume, data: push.data}
            let lane  = Swag.Shader.globalInvocationId().x
            let point: F32x3 = [0.5, 0.25 + 0.25 * cast(f32, lane), 0.5]
            writableAt!{F32x4}(push.result)[lane] = field.volumeRadiance(point)
        }
        """, files: [SwagProbes])

    let volume = ProbeVolume{counts: [2, 2, 2], storageCounts: [2, 2, 2], cascadeCount: 1, baseSpacing: 1,
                             spacing: [1, 0, 0, 0], raysPerProbe: 64, rayBudget: 512, atlasColumns: 4}
    var constants: [1] Shading.ProbeConstants
    volume.fillConstants(ref constants[0], {}, 1)
    var probes: [8 * Shading.ProbeDataTexels] Shading.U32x4
    for index in 8_u32
    {
        let at   = index * Shading.ProbeDataTexels
        let cell = Shading.probeCoordinate(index, [2, 2, 2])
        probes[at]     = [0, 0, 0, Shading.ProbeActive]
        probes[at + 1] = [cell.x, cell.y, cell.z, 8]
    }

    const LightTile = ProbeVolume.IrradianceTexels + 2
    const DepthTile = ProbeVolume.VisibilityTexels + 2
    let lightSize   = volume.atlasSize(ProbeVolume.IrradianceTexels)
    let depthSize   = volume.atlasSize(ProbeVolume.VisibilityTexels)
    var samples: [4, 3] Shading.F32x4
    for fixture in 4_u32
    {
        let layer = fixture & 1
        var irradiance, depth: Array!{Shading.F32x4}
        for _ in lightSize.height
        {
            for x in lightSize.width
            {
                let lit = (x / LightTile / 2) % 2 == layer
                let value = lit ? Math.ConstF32.Pi : 0.0_f32
                irradiance.add([value, value, value, 1])
            }
        }

        for _ in depthSize.height
        {
            for x in depthSize.width
            {
                let blocked = fixture >= 2 and (x / DepthTile / 2) % 2 == layer
                let distance = blocked ? 0.125_f32 : 4
                depth.add([distance, distance * distance, 0, 0])
            }
        }

        var trial: StageTrial
        trial.add(constants)
        trial.add(probes)
        trial.addEmpty(3 * #sizeof(Shading.F32x4))
        trial.addTexture(lightSize.width, lightSize.height, .Rgba32Float, irradiance.toSlice())
        trial.addTexture(depthSize.width, depthSize.height, .Rgba32Float, depth.toSlice())
        for table, index in [3_u32, 4, 5, 1]
        {
            trial.links.add({0, cast(u32, ProbeScene.Atlases + index), table})
        }

        trial.run!{#type [3] u32}({compute: Stage, name: "test.fogProbes"}, [0, 0, 0], func(push, tables)
        {
            deref push = [tables[0], tables[1], tables[2]]
        })

        let result = cast([*] const Shading.F32x4, trial.results[2].toSlice().buffer)
        for i in 3
        {
            samples[fixture, i] = result[i]
        }
    }

    for i in 3
    {
        Swag.check(Math.abs(samples[0, i].x - samples[1, 2 - i].x) < 0.0001, "the fog gives more weight to one half of the cell")
        Swag.check(samples[2, i].x < 0.0001 and samples[3, i].x < 0.0001, "fog sees through a blocker")
        Swag.check(samples[2, i].w > 0.99 and samples[3, i].w > 0.99, "blocked probes still cover the point")
    }

    Swag.require(Math.abs(samples[0, 1].x - 0.25) < 0.0001 and Math.abs(samples[1, 1].x - 0.25) < 0.0001)
}
