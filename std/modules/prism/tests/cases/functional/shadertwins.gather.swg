#global internal

using Core

// The filter between the probes of neighboring tiles, then the light of the pixels, at both resolutions.
#test
{
    for scale in 1_u32 to 2
    {
        // A random layout can leave a pixel whose probes weigh 1e-7 together: its light is then only rounding.
        let gather = GatherScene.create(12345)
        let views: [1] Shading.ScreenView = [gather.scene.view]
        var twins: ShaderTwins
        twins.tolerance = 1e-3
        twins.add(views)
        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, gather.scene.depth.toSlice())
        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, gather.scene.normals.toSlice())
        twins.addTexture(GatherScene.Width, GatherScene.Height, .Rgba32Float, gather.atlas.toSlice())
        twins.addImage(ScreenScene.Width / scale, ScreenScene.Height / scale, .Rgba16Float)
        let body = ScreenSpaceLighting.gatherFilterBody()
        twins.compareScreen!{Shading.GatherFilterPush}("gatherfilter.comp", body, {scale: scale}, func(push: *Shading.GatherFilterPush, tables: [..] const u32)
        {
            push.view        = tables[0]
            push.depth       = tables[1]
            push.normals     = tables[2]
            push.atlas       = tables[3]
            push.destination = tables[4]
        }, [GatherScene.TilesX, GatherScene.TilesY, 1])
        var lit: u32
        for light in Swag.makeSlice(cast([*] const Shading.F32x4, twins.swag[1].toSlice().buffer), ScreenScene.Width / scale * ScreenScene.Height / scale)
        {
            lit += light.w > 0.5 ? 1 : 0
        }

        Swag.require(lit > 500 / scale, Format.toString("% pixels have light", lit))
    }
}

// Publishes the observations of a few frames into the cache, then places the probes of the next one from it.
#test
{
    const Entry = 11 * 4 * 4_u64
    // Keep the same previous probes and guides across phases. Random layouts
    // can leave too few matches to exercise history even with a valid cache.
    const Seed = 12345_u32
    let gather = GatherScene.create(Seed)
    var cache: Array!{u8}
    cache.resize(32768 * Entry)
    cache.fill(0)
    for frame in 1_u32 to 6
    {
        var twins: ShaderTwins
        twins.tolerance = 1e-4
        twins.records   = 1
        twins.add(cache.toSlice())
        twins.addTexture(GatherScene.Width, GatherScene.Height, .Rgba32Float, gather.atlas.toSlice())
        let body = ScreenSpaceLighting.worldGatherBody()
        twins.compareScreen!{Shading.WorldGatherPush}("worldgather.comp", body, {frame: frame * 2, lightingAge: 100}, func(push: *Shading.WorldGatherPush, tables: [..] const u32)
        {
            push.cache = tables[0]
            push.atlas = tables[1]
        }, [GatherScene.TilesX, GatherScene.TilesY, 1], defines: ScreenSpaceLighting.WorldGatherUpdate)
        cache.clear()
        cache.add(twins.swag[0].toSlice())
    }

    var entries: u32
    for i in 32768_u64
    {
        entries += cast([*] const u32, cache.toSlice().buffer)[i * Entry / 4 + 3] > 1 ? 1 : 0
    }

    Swag.require(entries > 40, Format.toString("% entries", entries))
    for phase in 5_u32
    {
        // Without a history, with one that starts, with one that has settled, after a cut, and without a cache.
        let scale                             = 1 + phase % 2
        let probes                            = ProbeScene.create(false, isCentered: true, seed: Seed)
        let views:     [1] Shading.ScreenView = [gather.scene.view]
        let constants: [1] GpuProbeVolume     = [probes.constant]
        let isCut:     [1] f32                = [phase == 3 ? 1.0_f32 : 0]
        var random:    Random.Generator
        var light:     Array!{Shading.F32x4}
        var lengths:   Array!{f32}
        random.seedU32(Seed)
        for gather.scene.depth.count
        {
            lengths.add(random.nextF32(0, 16))
        }

        var twins: ShaderTwins
        twins.tolerance = 2e-3
        twins.add(views)
        twins.add(constants)
        twins.add(probes.data.toSlice())
        twins.add(cache.toSlice())
        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, gather.scene.depth.toSlice())
        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .Rgba32Float, gather.scene.normals.toSlice())
        twins.addTexture(GatherScene.Width, GatherScene.Height, .Rgba32Float, gather.atlas.toSlice())
        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, gather.scene.previous.toSlice())
        twins.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, lengths.toSlice())
        twins.addTexture(1, 1, .R32Float, isCut)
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
        twins.addImage(GatherScene.Width, GatherScene.TilesY * 10, .Rgba32Float)
        for table, i in [10_u32, 11, 13, 2]
        {
            twins.links.add({1, cast(u32, ProbeScene.Atlases + i), table})
        }

        let glsl  = ScreenSpaceLighting.gatherSource(false, true)
        let flags = phase == 0 ? 0_u32 : 3_u32
        let push  = Shading.GatherPush{params: [0, scale, 0, 1], extra: [phase == 4 ? 0_u32 : 1, 13, 100, cast #bit (u32, 0.05_f32)], history: [0, 0, 0, flags | ((phase == 1 ? 20_u32 : 200) << 2)]}
        twins.compare!{Shading.GatherPush}({glslCompute: glsl, swagCompute: ScreenSpaceLighting.swagOf("gatherplace.comp"), name: "gatherplace.comp"}, push, func(push: *Shading.GatherPush, tables: [..] const u32)
        {
            push.pass    = [tables[0], tables[4], tables[5], tables[1]]
            push.params  = [tables[12], push.params.y, tables[2], tables[8]]
            push.extra.x = push.extra.x != 0 ? tables[3] : 0
            push.history = [tables[6], tables[7], tables[9], push.history.w]
        }, [GatherScene.TilesX, GatherScene.TilesY, 1])

        // Some probes find the previous ones, and the cache guides others. How many depends on the order of the workgroups.
        var placed, matched, guided: u32
        let rows = Swag.makeSlice(cast([*] const Shading.F32x4, twins.swag[4].toSlice().buffer), GatherScene.Width * GatherScene.TilesY * 10)
        for tile in GatherScene.TilesY
        {
            for x in GatherScene.Width
            {
                let first = (tile * 10) * GatherScene.Width + x
                placed  += rows[first].w > 0 ? 1 : 0
                matched += rows[first + 3 * GatherScene.Width].z > 0 ? 1 : 0
                guided  += rows[first + 3 * GatherScene.Width].w > 0 ? 1 : 0
            }
        }

        Swag.require(placed > 50 and (matched > 0) == (phase == 1 or phase == 2 or phase == 4) and guided > 2, Format.toString("% probes, % with a history, % with a guide", placed, matched, guided))
    }
}
