#global internal

using Core

// The part of the image behind the glass that a layer changes.
#test
{
    var twins:  ShaderTwins
    var random: Random.Generator
    var texels: Array!{Shading.F32x4}
    for 40 * 30
    {
        texels.add([random.nextF32(), random.nextF32(), random.nextF32(), random.nextF32(-0.2, 1.2)])
    }

    twins.addTexture(40, 30, .Rgba32Float, texels.toSlice())
    twins.addImage(40, 30, .Rgba16Float)
    twins.compare!{Shading.TransmissionRefreshPush}(Renderer.TransmissionRefreshShaders, {region: [3, 5, 38, 30], background: [0.5, 0.25, 2, 1]}, func(push: *Shading.TransmissionRefreshPush, tables: [..] const u32)
    {
        push.source      = tables[0]
        push.destination = tables[1]
    }, [5, 4, 1])
}

// One level of the transmission source from another whose size is odd, and three from one that halves exactly.
#test
{
    var random: Random.Generator
    var halves: Array!{u16}
    for 64 * 48 * 4
    {
        halves.add(Usd.floatToHalf(random.nextF32(0, 3)))
    }

    let bytes = Swag.makeSlice(cast([*] const u8, halves.toSlice().buffer), 64 * 48 * 8)
    for isExact in [false, true]
    {
        var twins: ShaderTwins
        let size:  Shading.U32x2 = isExact ? cast(Shading.U32x2, [64, 48]) : cast(Shading.U32x2, [61, 47])
        twins.tolerance = 1e-3
        twins.addImage(size.x, size.y, .Rgba16Float, bytes[0 until cast(u64, size.x * size.y * 8)])
        twins.addImage(size.x / 2, size.y / 2, .Rgba16Float)
        twins.addImage(16, 12, .Rgba16Float)
        twins.addImage(8, 6, .Rgba16Float)
        twins.compare!{Shading.DownsamplePush}(Renderer.DownsampleShaders, {second: isExact ? 1 : 0, region: [0, 0, size.x / 2, size.y / 2]}, func(push: *Shading.DownsamplePush, tables: [..] const u32)
        {
            push.source      = tables[0]
            push.destination = tables[1]
            push.third       = push.second != 0 ? tables[3] : 0
            push.second      = push.second != 0 ? tables[2] : 0
        }, [4, 3, 1])
    }
}

// The joints of three instances, of which one has none and one more than a workgroup.
#test
{
    var twins:    ShaderTwins
    var random:   Random.Generator
    var elements: Array!{Shading.F32x4}
    for 100 * 3 * 2
    {
        elements.add([random.nextF32(-1, 1), random.nextF32(-1, 1), random.nextF32(-1, 1), random.nextF32(-1, 1)])
    }

    twins.tolerance = 1e-6
    twins.add(elements.toSlice())
    twins.add(elements.toSlice())
    twins.add!{u32}([0, 90, 6, 0, 0, 0, 0, 0, 270, 100, 300, 0])
    twins.compare!{Shading.JointPalettePush}(DeformationResources.PaletteShaders, {}, func(push: *Shading.JointPalettePush, tables: [..] const u32)
    {
        push.tables = [tables[0], tables[1], tables[2], 3]
    }, [5, 1, 1])
}

// The range of the depths of each tile, from a depth or from the levels of ranges, and the copy of texels that are tiles.
#test
{
    var random: Random.Generator
    var texels: Array!{Shading.F32x2}
    for 70 * 50
    {
        let near = random.nextF32()
        texels.add([near, near + random.nextF32()])
    }

    for kind in 3_u32
    {
        var twins: ShaderTwins
        twins.addTexture(70, 50, .Rg32Float, texels.toSlice())
        twins.addEmpty(70 * 50 * 8)
        let isCopy = kind == 2
        twins.compare!{Shading.StreamingDepthPush}(StreamingOcclusion.DepthShaders, {tables: [0, 0, 0, kind], size: [70, 50, isCopy ? 1 : 16, isCopy ? 70 : 5]}, func(push: *Shading.StreamingDepthPush, tables: [..] const u32)
        {
            push.tables = [tables[1], tables[2], tables[0], push.tables.w == 0 ? 0 : 1]
        }, [isCopy ? 9 : 5, isCopy ? 7 : 4, 1])
    }
}
