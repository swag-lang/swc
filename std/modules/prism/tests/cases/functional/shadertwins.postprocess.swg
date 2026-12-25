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

// A frame brought to a larger size alone, then with the frames before it, for each way that the camera got there.
#test
{
    const SceneWidth   = ScreenScene.Width
    const SceneHeight  = ScreenScene.Height
    const OutputWidth  = 144_u32
    const OutputHeight = 96_u32
    for kind in 13_u32
    {
        let scene = ScreenScene.create(kind == 11, kind % 4 == 1 ? SceneCamera.Moved : kind % 4 == 2 ? .Turned : kind % 4 == 3 ? .Still : .Moved)
        let views:  [1] Shading.ScreenView = [scene.view]
        var random: Random.Generator
        random.seedU32(kind + 5)
        var colors, opaques, history, weights: Array!{Shading.F32x4}
        for normal, i in scene.normals
        {
            // Thin bright lines, on a picture that has some noise.
            let isLine = i % 37 == 0 or i / SceneWidth == 20
            let light  = (isLine ? 6.0_f32 : 0.3 + normal.y) * random.nextF32(0.9, 1.1)
            let color: Shading.F32x4 = [light * normal.x, light * 0.7, light * normal.z, 1]
            colors.add(color)
            opaques.add(i % SceneWidth > 50 ? color * 0.6 : color)
        }

        for y in OutputHeight
        {
            for x in OutputWidth
            {
                let color = colors[cast(u64, y * 2 / 3) * SceneWidth + x * 2 / 3]
                history.add(color * random.nextF32(0.8, 1.2))
                weights.add([random.nextF32(0, 16), x % 3 == 0 ? random.nextF32() : 0, color.y * 0.05, x % 6 == 0 ? 1.0_f32 : 0])
            }
        }

        let isCut: [1] f32 = [kind == 10 ? 1.0_f32 : 0]
        let isTemporal     = kind != 0
        var twins: ShaderTwins
        twins.tolerance = 2e-3
        twins.add(views)
        twins.addTexture(SceneWidth, SceneHeight, .Rgba32Float, colors.toSlice())
        twins.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
        twins.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.motion.toSlice())
        twins.addTexture(OutputWidth, OutputHeight, .Rgba32Float, history.toSlice())
        twins.addTexture(OutputWidth, OutputHeight, .Rgba32Float, weights.toSlice())
        twins.addTexture(SceneWidth, SceneHeight, .R32Float, scene.previous.toSlice())
        twins.addTexture(1, 1, .R32Float, isCut)
        twins.addTexture(SceneWidth, SceneHeight, .Rgba32Float, opaques.toSlice())
        twins.addImage(OutputWidth, OutputHeight, .Rgba16Float)
        twins.addImage(OutputWidth, OutputHeight, .Rgba16Float)
        let push = Shading.UpscalePush{
            hasHistory: isTemporal and kind != 12 ? 1 : 0,
            width: OutputWidth, height: OutputHeight,
            clipGamma: 1.2, maxWeight: 16, lockDecay: 0.125, depthTolerance: 0.05,
            opaque: kind > 4 and kind < 9 ? 1 : 0, response: 2}
        let glsl = Upscaler.source(isTemporal)
        twins.compare!{Shading.UpscalePush}(Upscaler.shaders(glsl, isTemporal), push, func(push: *Shading.UpscalePush, tables: [..] const u32)
        {
            push.view              = tables[0]
            push.color             = tables[1]
            push.depth             = tables[2]
            push.motion            = tables[3]
            push.history           = tables[4]
            push.weights           = tables[5]
            push.previousDepth     = tables[6]
            push.cut               = tables[7]
            push.opaque            = push.opaque != 0 ? tables[8] : 0
            push.destination       = tables[9]
            push.weightDestination = tables[10]
        }, [18, 12, 1])

        // The frames before it change what is written, except after a cut.
        let written = cast([*] const f32, twins.swag[2].toSlice().buffer)
        var kept: u32
        for i in cast(u64, OutputWidth * OutputHeight)
        {
            kept += written[i * 4] > 1 ? 1 : 0
        }

        Swag.require((kept > OutputWidth * OutputHeight / 2) == (isTemporal and kind != 12 and kind != 10), Format.toString("% texels of kind % have a history", kept, kind))
    }
}
