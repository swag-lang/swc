#global internal

using Core

const Width  = 90_u32
const Height = 61_u32

// Returns a picture with dark and bright parts, and a border between them.
func sceneTexels()->Array!{Shading.F32x4}
{
    var result: #returntype
    var random: Random.Generator
    random.seedU32(77)
    for y in Height
    {
        for x in Width
        {
            let scale = x > 40 and y < 30 ? 24.0_f32 : 0.2
            result.add([random.nextF32() * scale, random.nextF32() * scale, random.nextF32() * scale, 1])
        }
    }

    return result
}

// Each step of the bloom chain, on sizes that are odd in one direction, and down to those smaller than a workgroup.
#test
{
    const Source = 0xFFFF_FFFF_u32
    let texels = sceneTexels()
    var chain  = sceneTexels()
    chain.add(texels.toSlice())
    for sizes in [cast(Shading.S32x4, [90, 61, 45, 30]), [32, 32, 16, 16], [16, 16, 8, 8], [8, 8, 4, 4], [4, 4, 2, 2], [5, 3, 2, 1]]
    {
        for isUp in [false, true]
        {
            var twins: ShaderTwins
            twins.tolerance = 1e-5
            twins.add(chain.toSlice())
            twins.addTexture(Width, Height, .Rgba32Float, texels.toSlice())
            let half    = cast(u32, sizes.x * sizes.y)
            let isFirst = sizes.x == cast(s32, Width)
            let push    = Shading.BloomPush{
                tables: [0, 0, 0, isUp ? 1 : 0],
                sizes: isUp ? sizes.zwxy : sizes,
                offsets: isUp ? [0, half, isFirst ? Source : half, 0] : [isFirst ? Source : 0, half, 0, 0]}
            twins.compare!{Shading.BloomPush}(PostProcess.BloomShaders, push, func(push: *Shading.BloomPush, tables: [..] const u32)
            {
                push.tables = [tables[0], tables[1], tables[2], push.tables.w]
            }, [cast(u32, push.sizes.z + 7) / 8, cast(u32, push.sizes.w + 7) / 8, 1])
        }
    }
}

// The counts of the histogram, then the exposure made of them, at once and after some time.
#test
{
    var twins: ShaderTwins
    let texels = sceneTexels()
    twins.addEmpty(256)
    twins.addTexture(Width, Height, .Rgba32Float, texels.toSlice())
    twins.compare!{Shading.HistogramPush}(PostProcess.HistogramShaders, {size: [90, 61, 0, 0], range: [-16, 32, 16, 8]}, func(push: *Shading.HistogramPush, tables: [..] const u32)
    {
        push.tables = [tables[0], tables[1], tables[2], 0]
    }, [6, 4, 1])

    let bins = cast([*] const u32, twins.swag[0].toSlice().buffer)
    var total: u32
    for i in 64
    {
        total += bins[i]
    }

    Swag.require(total > Width * Height * 16)
    for isFirst in [0_u32, 1]
    {
        var resolve: ShaderTwins
        resolve.tolerance = 1e-5
        resolve.add(Swag.makeSlice(bins, 64))
        resolve.add!{f32}([3, 0.1, -2, 0])
        resolve.compare!{Shading.ExposurePush}(PostProcess.ResolveShaders, {tables: [0, 0, isFirst, 0], range: [-16, 32, 0.7, 0.5], limits: [-4, 12, 0.3, 0.1], extra: [0.9, 0, 0, 0]}, func(push: *Shading.ExposurePush, tables: [..] const u32)
        {
            push.tables = [tables[0], tables[1], push.tables.z, 0]
        })
    }
}

// The map of the local exposure, whose last cells are clipped.
#test
{
    var twins: ShaderTwins
    twins.tolerance = 1e-5
    let texels = sceneTexels()
    twins.addEmpty(12 * 8 * 16)
    twins.addTexture(Width, Height, .Rgba32Float, texels.toSlice())
    twins.compare!{Shading.LocalExposurePush}(PostProcess.LocalShaders, {sizes: [90, 61, 12, 8], parameters: [8, 2, 0, 0]}, func(push: *Shading.LocalExposurePush, tables: [..] const u32)
    {
        push.tables = [tables[0], tables[1], tables[2], 0]
    }, [2, 1, 1])
}
