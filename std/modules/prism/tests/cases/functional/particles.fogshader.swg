#global private

using Core

// The two fog shaders read the same particle records and skip the unoccupied bins.
#test
{
    const Columns = 12_u32
    const Rows    = 8_u32
    const Slices  = 24_u32
    const Far     = 12_f32
    let scene = ScreenScene.create()
    let views = [scene.view]
    let mask  = cast #bit (f32, 0x10001_u32)
    let volumes: [5] Shading.F32x4 = [[0, 0, 0, 100], [2, 1, 0, 1], [0, 0, 0, 0],
                                      [mask, 0, mask, 0], [mask, 0, 0, 0]]
    var reach: [Columns * Rows] f32
    for index in reach.count
    {
        reach[index] = Far
    }

    var twins = ShaderTwins{tolerance: 1e-3}
    twins.add(views)
    twins.add(volumes)
    twins.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, scene.depth.toSlice())
    twins.addTexture(Columns, Rows, .R32Float, reach)
    twins.addVolumeImage(Columns, Rows, Slices, .Rgba16Float)
    let push = Shading.FogLightPush{size: Columns | (Rows << 16), slices: Slices | (1 << 24),
                                    far: Far, flags: Shading.FogParticleBins}
    let glsl = ScreenSpaceLighting.fogSource(FogCachedInjectPipeline)
    twins.compare!{Shading.FogLightPush}(fogShaders(glsl, FogCachedInjectPipeline), push, func(push, tables)
    {
        push.view        = tables[0]
        push.volumes     = tables[1]
        push.depth       = tables[2]
        push.reach       = tables[3]
        push.destination = tables[4]
    }, [2, 1, Slices])

    let cells    = cast([*] const Shading.F32x4, twins.swag[2].toSlice().buffer)
    let occupied = cells[0]
    let empty    = cells[Columns - 1]
    Swag.require(occupied.x > 0.007 and occupied.w > 0.95)
    Swag.require(empty.x == 0 and empty.w == 0)
}

private func litPuff(shadow: bool, noise: f32, seed: f32, scale = 1.85_f32)->Array!{Shading.F32x4}
{
    const Size   = 16_u32
    const Slices = 48_u32
    const Far    = 8_f32
    let scene  = ScreenScene.create()
    let view   = ref scene.view
    let toward = view.inverseView[2].xyz
    let center = view.inverseView[3].xyz - toward * 2.85
    let mask   = cast #bit (f32, 0x10001_u32)
    var records: [9] Shading.F32x4
    records[0] = [center.x, center.y, center.z, 1.28]
    records[1] = [0, 0, 0, 4]
    records[2] = [noise, scale, seed, 7]
    for i in 3 until records.count
    {
        records[i] = [mask, mask, mask, mask]
    }

    var depth: [ScreenScene.Width * ScreenScene.Height] f32
    for i in depth.count
    {
        depth[i] = 1
    }

    var reach: [Size * Size] f32
    for i in reach.count
    {
        reach[i] = Far
    }

    var twins = ShaderTwins{tolerance: 2e-3}
    twins.add([scene.view])
    twins.add(records)
    twins.addTexture(ScreenScene.Width, ScreenScene.Height, .R32Float, depth)
    twins.addTexture(Size, Size, .R32Float, reach)
    twins.addVolumeImage(Size, Size, Slices, .Rgba16Float)
    let push = Shading.FogLightPush{size: Size | (Size << 16), slices: Slices | (1 << 24),
                                    far: Far, illuminance: [12, 8, 4], toward: toward,
                                    flags: Shading.FogParticleBins |
                                           (shadow ? Shading.FogParticleShadows : 0) |
                                           (noise > 0 ? Shading.FogParticleTwoSamples : 0)}
    let glsl = ScreenSpaceLighting.fogSource(FogCachedInjectPipeline)
    twins.compare!{Shading.FogLightPush}(fogShaders(glsl, FogCachedInjectPipeline), push, func(push, tables)
    {
        push.view        = tables[0]
        push.volumes     = tables[1]
        push.depth       = tables[2]
        push.reach       = tables[3]
        push.destination = tables[4]
    }, [2, 2, Slices])
    var result: #returntype
    result.add(Swag.makeSlice(cast([*] const Shading.F32x4, twins.swag[2].toSlice().buffer), Size * Size * Slices))
    return #move result
}

// Self-shadowing changes scattered light without changing the amount of medium.
// Noise seed changes extinction itself and both shader languages agree on the result.
#test
{
    let open       = litPuff(false, 0, 0)
    let shaded     = litPuff(true, 0, 0)
    let firstNoise = litPuff(true, 1, 15)
    let otherNoise = litPuff(true, 1, 227)
    let fineNoise  = litPuff(true, 1, 15, 2.8)
    var lit, dark: f32
    var seeded, finer: bool
    for cell, index in open.toSlice()
    {
        Swag.require(cell.w == shaded[index].w)
        lit    += cell.x
        dark   += shaded[index].x
        seeded = seeded or firstNoise[index].w != otherNoise[index].w
        finer  = finer or firstNoise[index].w != fineNoise[index].w
    }

    Swag.require(lit > 0 and dark > 0 and dark < lit * 0.7)
    Swag.require(seeded and finer)
}
