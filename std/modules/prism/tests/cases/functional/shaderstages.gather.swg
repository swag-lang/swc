#global internal

using Core

private const Layout = GatherScene.Spacing << 8

private func runFilter(trial: *StageTrial, shaders: ShaderSources, scale: u32, groups: [3] u32)
{
    trial.run!{Shading.GatherFilterPush}(shaders, {layout: scale | Layout}, func(push: *Shading.GatherFilterPush, tables: [..] const u32)
    {
        push.view        = tables[0]
        push.depth       = tables[1]
        push.normals     = tables[2]
        push.records     = tables[3]
        push.source      = tables[4]
        push.destination = tables[5]
        // The textures come before the images, and the sampler last.
        if tables.count > 8
        {
            push.radiance    = tables[5]
            push.destination = tables[6]
            push.mirrored    = tables[7]
        }
    }, groups)
}

private func addFilterInputs(trial: *StageTrial, gather: *const GatherScene)
{
    let views: [1] Shading.ScreenView = [gather.scene.view]
    trial.add(views)
    trial.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, gather.scene.depth.toSlice())
    trial.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, gather.scene.normals.toSlice())
    trial.addTexture(GatherScene.Width, GatherScene.Height, .Rgba32Float, gather.records.toSlice())
}

private func imageOf(trial: *const StageTrial, count: u64)->[..] const Shading.F32x4
{
    return Swag.makeSlice(cast([*] const Shading.F32x4, trial.results[1].toSlice().buffer), count)
}

// The texels of a map each cover one direction of the world, and together they have no side.
#test
{
    var sum: Shading.F32x3
    for i in 64_s32
    {
        let direction = Shading.gatherTexelDirection([i & 7, i >> 3])
        Swag.require(Math.abs(Swag.vecLength(direction) - 1) < 1e-4)
        sum += direction
    }

    Swag.require(Swag.vecLength(sum) < 1e-3)
}

// The light that neighboring probes share, its projection, then the light of the pixels, at both resolutions.
#test
{
    for scale in 1_u32 to 2
    {
        let gather = GatherScene.create(12345)
        var spread: StageTrial
        addFilterInputs(ref spread, ref gather)
        spread.addTexture(GatherScene.LightWidth, GatherScene.LightHeight, .Rgba32Float, gather.light.toSlice())
        spread.addImage(GatherScene.LightWidth, GatherScene.LightHeight, .Rgba16Float)
        runFilter(ref spread, ScreenSpaceLighting.ProbeFilterShaders, scale, [GatherScene.TilesX * 2, GatherScene.TilesY * 2, 1])
        let light = imageOf(ref spread, cast(u64, GatherScene.LightWidth) * GatherScene.LightHeight)

        // A mean never leaves the range of what it averages.
        for texel in light
        {
            Swag.require(texel.x >= 0 and texel.x <= 1.001)
        }

        var project: StageTrial
        addFilterInputs(ref project, ref gather)
        project.addTexture(GatherScene.LightWidth, GatherScene.LightHeight, .Rgba32Float, light)
        project.addImage(GatherScene.TilesX * 12, GatherScene.TilesY * 3, .Rgba16Float)
        runFilter(ref project, ScreenSpaceLighting.ProbeProjectShaders, scale, [GatherScene.TilesX * 2, GatherScene.TilesY * 2, 1])

        var trial: StageTrial
        addFilterInputs(ref trial, ref gather)
        trial.addTexture(GatherScene.TilesX * 12, GatherScene.TilesY * 3, .Rgba32Float, imageOf(ref project, cast(u64, GatherScene.TilesX) * 36 * GatherScene.TilesY))
        trial.addImage(ScreenScene.Width / scale, ScreenScene.Height / scale, .Rgba16Float)
        runFilter(ref trial, ScreenSpaceLighting.GatherFilterShaders, scale, [(ScreenScene.Width / scale + 7) / 8, (ScreenScene.Height / scale + 7) / 8, 1])
        var lit: u32
        for value in imageOf(ref trial, cast(u64, ScreenScene.Width / scale) * (ScreenScene.Height / scale))
        {
            lit += value.w > 0.5 ? 1 : 0
        }

        Swag.require(lit > 500 / (scale * scale), Format.toString("% pixels have light", lit))
    }
}

// Under the same light from every side, a surface mirrors what it receives, whatever its roughness. No ray goes below the floor, and
// a grazing view does not darken it.
#test
{
    var gather = GatherScene.create(12345)
    for i in gather.scene.normals.count
    {
        gather.scene.normals[i].z = cast(f32, i % 11) / 10
    }

    var uniform: Array!{Shading.F32x4}
    for texel, i in gather.light
    {
        let x         = cast(s32, i % GatherScene.LightWidth)
        let y         = cast(s32, i / GatherScene.LightWidth)
        let direction = Shading.gatherTexelDirection([x & 7, y & 7])
        uniform.add(direction.y > 0 ? cast(Shading.F32x4, [0.5, 0.25, 0.125, Math.abs(texel.w)]) : cast(Shading.F32x4, [100, 100, 100, -1]))
    }

    var project: StageTrial
    addFilterInputs(ref project, ref gather)
    project.addTexture(GatherScene.LightWidth, GatherScene.LightHeight, .Rgba32Float, uniform.toSlice())
    project.addImage(GatherScene.TilesX * 12, GatherScene.TilesY * 3, .Rgba16Float)
    runFilter(ref project, ScreenSpaceLighting.ProbeProjectShaders, 1, [GatherScene.TilesX * 2, GatherScene.TilesY * 2, 1])

    // Past the range of a half float, a light stays a number: the history would keep for ever what is not one.
    for isInfinite in [false, true]
    {
        for ref texel in uniform
        {
            texel.x = isInfinite ? cast #bit (f32, 0x7F800000_u32) : texel.x
        }

        var trial: StageTrial
        addFilterInputs(ref trial, ref gather)
        trial.addTexture(GatherScene.TilesX * 12, GatherScene.TilesY * 3, .Rgba32Float, imageOf(ref project, cast(u64, GatherScene.TilesX) * 36 * GatherScene.TilesY))
        trial.addImage(ScreenScene.Width, ScreenScene.Height, .Rgba16Float)
        trial.addImage(ScreenScene.Width, ScreenScene.Height, .Rgba16Float)
        trial.addTexture(GatherScene.LightWidth, GatherScene.LightHeight, .Rgba32Float, uniform.toSlice())
        runFilter(ref trial, ScreenSpaceLighting.GatherFilterShaders, 1, [(ScreenScene.Width + 7) / 8, (ScreenScene.Height + 7) / 8, 1])
        let received = imageOf(ref trial, cast(u64, ScreenScene.Width) * ScreenScene.Height)
        let mirrored = Swag.makeSlice(cast([*] const Shading.F32x4, trial.results[2].toSlice().buffer), received.count)
        var lit: u32
        for value, i in mirrored
        {
            Swag.require(value.w == received[i].w)
            let packed = gather.scene.normals[i]
            if not isInfinite and value.w > 0.5 and Shading.decodeOctahedral([packed.x, packed.y]).y > 0.99
            {
                lit += 1
                Swag.require(Math.abs(value.x - 0.5) < 0.01 and Math.abs(value.z - 0.125) < 0.01, Format.toString("% and % at pixel %", value.x, value.z, i))
            }
        }

        Swag.require(isInfinite or lit > 500, Format.toString("% pixels have light", lit))
    }
}

// Places the probes: one for each tile that the grid meets a surface in, and others where the surfaces of a tile are apart.
#test
{
    let gather = GatherScene.create(12345)
    let probes = ProbeScene.create(false, isCentered: true, seed: 12345)
    let views:     [1] Shading.ScreenView     = [gather.scene.view]
    let constants: [1] Shading.ProbeConstants = [probes.constant]
    var random: Random.Generator
    random.seedU32(12345)
    var trial: StageTrial
    trial.add(views)
    trial.add(constants)
    trial.add(probes.data.toSlice())
    trial.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, gather.scene.depth.toSlice())
    trial.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, gather.scene.normals.toSlice())
    probes.addAtlases(ref trial, ref random)
    trial.addImage(GatherScene.Width, GatherScene.Height, .Rgba32Float)
    for table, i in [5_u32, 6]
    {
        trial.links.add({1, cast(u32, ProbeScene.Atlases + i), table})
    }

    trial.links.add({1, cast(u32, ProbeScene.Atlases + 3), 2})
    trial.run!{Shading.GatherPush}(ScreenSpaceLighting.GatherPlaceShaders, {params: [0, 1 | Layout, 0, 0]}, func(push: *Shading.GatherPush, tables: [..] const u32)
    {
        push.pass   = [tables[0], tables[3], tables[4], tables[1]]
        push.params = [tables[7], push.params.y, tables[2], 0]
    }, [GatherScene.TilesX, GatherScene.TilesY, 1])
    var regular, extra: u32
    let records = Swag.makeSlice(cast([*] const Shading.F32x4, trial.results[3].toSlice().buffer), cast(u64, GatherScene.Width) * GatherScene.Height)
    for tile in GatherScene.TilesY
    {
        for x in GatherScene.Width
        {
            let isPlaced = records[tile * 3 * GatherScene.Width + x].w > 0
            regular += isPlaced and x % 4 == 0 ? 1 : 0
            extra   += isPlaced and x % 4 != 0 ? 1 : 0
        }
    }

    Swag.require(regular > 20 and extra > 0 and extra < regular * 3, Format.toString("% probes on the grid and % others", regular, extra))
}
