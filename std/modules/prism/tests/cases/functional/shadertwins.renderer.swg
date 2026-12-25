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

// The alpha layers of a rectangle inside a larger image.
#test
{
    var twins: ShaderTwins
    twins.addEmpty(70 * 20 * 16)
    let glsl = Renderer.alphaClearSource()
    twins.compare!{Shading.AlphaClearPush}(Renderer.alphaClearShaders(glsl), {width: 70, left: 5, top: 3, right: 68, bottom: 19}, func(push: *Shading.AlphaClearPush, tables: [..] const u32)
    {
        push.layers = tables[0]
    }, [2, 8, 1])
}

// Blocks of the texture compressor, with an alpha that is full, null, or neither, and texels that repeat at the edges.
#test
{
    const Width  = 37_u32
    const Height = 30_u32
    var random: Random.Generator
    var texels: Array!{u32}
    for i in cast(u64, Width) * Height
    {
        let kind  = (i / 4) % 3
        let alpha = kind == 0 ? 0xFF000000_u32 : kind == 1 ? 0_u32 : random.nextU32() & 0xFF000000
        texels.add((random.nextU32() & 0x3F7F0F) | alpha)
    }

    var twins: ShaderTwins
    twins.add(texels.toSlice())
    twins.addEmpty(10 * 8 * 16)
    twins.compare!{Shading.CookPush}(VulkanBc7Encoder.Shaders, {width: Width, height: Height}, func(push: *Shading.CookPush, tables: [..] const u32)
    {
        push.source      = tables[0]
        push.destination = tables[1]
    }, [2, 1, 1])
}

// The lists of the clusters, each pass from what the previous one wrote.
#test
{
    var world = scatteredLights(400)
    var grid: LightGrid
    grid.buildWithSun(ref world, gridView(), {}, onGpu: true)
    let clusters = grid.tilesX * grid.tilesY * LightGrid.Slices
    let list     = 16 + clusters * 2
    var words:   Array!{u32}
    words.resize(list + grid.indexCapacity)
    words.fill(0)
    words[8]  = grid.tilesX
    words[9]  = grid.tilesY
    words[10] = LightGrid.Slices
    words[14] = 4
    words[15] = list / 4
    let push = Shading.LightClusterPush{inputWord: cast(u32, words.count), boundCount: cast(u32, grid.bounds.count)}
    words.add(grid.buildWords.toSlice())
    for pass in LightGrid.ClusterPassCount
    {
        var twins: ShaderTwins
        twins.add(words.toSlice())
        let glsl = LightGrid.clusterSource(pass)
        twins.compare!{Shading.LightClusterPush}(LightGrid.clusterShaders(pass, glsl), push, func(push: *Shading.LightClusterPush, tables: [..] const u32)
        {
            push.lightData = tables[0]
        }, [pass == 1 ? 1_u32 : (clusters + 63) / 64, 1, 1])
        words.clear()
        words.add(Swag.makeSlice(cast([*] const u32, twins.swag[0].toSlice().buffer), twins.swag[0].count / 4))
    }

    // The lists are those of the CPU.
    var serial: LightGrid
    serial.buildWithSun(ref world, gridView(), {})
    Swag.require(serial.indices.count > 1000)
    for index in serial.indices.count
    {
        Swag.require(words[list + index] == serial.indices[index])
    }
}
