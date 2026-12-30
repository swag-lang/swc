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
        for kind in 3_u32
        {
            let isUp     = kind != 0
            let weighted = kind == 2
            var trial: StageTrial
            trial.add(chain.toSlice())
            trial.addTexture(Width, Height, .Rgba32Float, texels.toSlice())
            let half    = cast(u32, sizes.x * sizes.y)
            let isFirst = sizes.x == cast(s32, Width)
            let shaders = weighted ? PostProcess.BloomSpreadShaders : PostProcess.BloomShaders
            let coarse  = cast #bit (u32, 0.6_f32)
            let detail  = cast #bit (u32, isFirst ? 0.0_f32 : 0.4_f32)
            let push    = Shading.BloomPush{
                tables: [0, 0, coarse, isUp ? 1 : 0],
                sizes: isUp ? sizes.zwxy : sizes,
                offsets: isUp ? [0, half, isFirst ? Source : half, detail] : [isFirst ? Source : 0, half, 0, 0]}
            trial.run!{Shading.BloomPush}(shaders, push, func(push: *Shading.BloomPush, tables: [..] const u32)
            {
                push.tables = [tables[0], tables[1], push.tables.z, push.tables.w]
            }, [cast(u32, push.sizes.z + 7) / 8, cast(u32, push.sizes.w + 7) / 8, 1])
        }
    }
}

// The counts of the histogram, then the exposure made of them, at once and after some time.
#test
{
    var trial: StageTrial
    let texels = sceneTexels()
    trial.addEmpty(PostProcess.HistogramWords * #sizeof(u32))
    trial.addTexture(Width, Height, .Rgba32Float, texels.toSlice())
    trial.run!{Shading.HistogramPush}(PostProcess.HistogramShaders, countingPush(Width, Height), func(push: *Shading.HistogramPush, tables: [..] const u32)
    {
        push.tables = [tables[0], tables[1], tables[2], push.tables.w]
    }, [6, 4, 1])

    let bins = cast([*] const u32, trial.results[0].toSlice().buffer)
    var total: u32
    for stripe in PostProcess.HistogramStripes
    {
        for bin in PostProcess.HistogramBins
        {
            total += bins[stripe * PostProcess.HistogramBins * 2 + bin]
        }
    }

    Swag.require(total > Width * Height * 16)
    for isFirst in [0_u32, 1]
    {
        var resolve: StageTrial
        resolve.add(Swag.makeSlice(bins, PostProcess.HistogramWords))
        resolve.add!{f32}([3, 0.1, -2, 0])
        resolve.run!{Shading.ExposurePush}(PostProcess.ResolveShaders, {tables: [0, 0, isFirst, PostProcess.HistogramStripes], range: [-16, 32, 0.7, 0.5], limits: [-4, 12, 0.3, 0.1], extra: [0.9, 1.0_f32 / 256]}, func(push: *Shading.ExposurePush, tables: [..] const u32)
        {
            push.tables = [tables[0], tables[1], push.tables.z, push.tables.w]
        })
    }
}

// The map of the local exposure, whose last cells are clipped.
#test
{
    var trial: StageTrial
    let texels = sceneTexels()
    trial.addEmpty(12 * 8 * 16)
    trial.addTexture(Width, Height, .Rgba32Float, texels.toSlice())
    trial.run!{Shading.LocalExposurePush}(PostProcess.LocalShaders, {sizes: [90, 61, 12, 8], parameters: [8, 2, 0, 0]}, func(push: *Shading.LocalExposurePush, tables: [..] const u32)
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

    // A linear sample may straddle a carry into the high byte.
    let left  = Upscaler.MaxWeight * 255 / 65535
    let right = Upscaler.MaxWeight * 256 / 65535
    let mixed = (Shading.packUpscaleWeight(left, Upscaler.MaxWeight) + Shading.packUpscaleWeight(right, Upscaler.MaxWeight)) * 0.5
    Swag.require(Core.Math.abs(Shading.unpackUpscaleWeight(mixed, Upscaler.MaxWeight) - (left + right) * 0.5) < 1e-6)

    for kind in 13_u32
    {
        let scene = ScreenScene.create(kind == 11, kind % 4 == 1 ? SceneCamera.Moved : kind % 4 == 2 ? .Turned : kind % 4 == 3 ? .Still : .Moved)
        let views:  [1] Shading.ScreenView = [scene.view]
        var random: Random.Generator
        random.seedU32(kind + 5)
        var colors, opaques, history: Array!{Shading.F32x4}
        var weights: Array!{#type [4] u8}
        var locks: Array!{u16}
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
                let packed   = Shading.packUpscaleWeight(random.nextF32(0, Upscaler.MaxWeight), Upscaler.MaxWeight)
                let lifetime = cast(u8, x % 3 == 0 ? random.nextF32() * 255 + 0.5 : 0)
                let reactive = cast(u8, x % 6 == 0 ? 255 : 0)
                weights.add([cast(u8, packed.x * 255 + 0.5), lifetime, cast(u8, packed.y * 255 + 0.5), reactive])
                locks.add(Gpu.CpuTexel.floatToHalf(color.y * 0.05 * lifetime / 255))
            }
        }

        let isCut: [1] f32 = [kind == 10 ? 1.0_f32 : 0]
        let isTemporal     = kind != 0
        var trial: StageTrial
        trial.add(views)
        trial.addTexture(SceneWidth, SceneHeight, .Rgba32Float, colors.toSlice())
        trial.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
        trial.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.motion.toSlice())
        trial.addTexture(OutputWidth, OutputHeight, .Rgba32Float, history.toSlice())
        trial.addTexture(OutputWidth, OutputHeight, Upscaler.WeightFormat, weights.toSlice())
        trial.addTexture(SceneWidth, SceneHeight, .R32Float, scene.previous.toSlice())
        trial.addTexture(1, 1, .R32Float, isCut)
        trial.addTexture(SceneWidth, SceneHeight, .Rgba32Float, opaques.toSlice())
        trial.addTexture(OutputWidth, OutputHeight, Upscaler.LockFormat, locks.toSlice())
        trial.addImage(OutputWidth, OutputHeight, Upscaler.OutputFormat)
        trial.addImage(OutputWidth, OutputHeight, Upscaler.WeightFormat)
        trial.addImage(OutputWidth, OutputHeight, Upscaler.LockFormat)
        let push = Shading.UpscalePush{
            hasHistory: isTemporal and kind != 12 ? 1 : 0,
            width: OutputWidth, height: OutputHeight,
            clipGamma: 1.2, maxWeight: Upscaler.MaxWeight, lockDecay: 0.125, depthTolerance: 0.05,
            opaque: kind > 4 and kind < 9 ? 1 : 0, response: 2}
        trial.run!{Shading.UpscalePush}(Upscaler.shaders(isTemporal), push, func(push: *Shading.UpscalePush, tables: [..] const u32)
        {
            push.view              = tables[0]
            push.color             = tables[1]
            push.depth             = tables[2]
            push.motion            = tables[3]
            push.history           = tables[4]
            push.weights           = tables[5]
            push.previousDepth     = tables[6]
            push.cut               = tables[7]
            push.opaque            = push.opaque.exists() ? tables[8] : 0
            push.lockLuminance     = tables[9]
            push.destination       = tables[10]
            push.weightDestination = tables[11]
            push.lockDestination   = tables[12]
        }, [18, 12, 1])

        // The frames before it change what is written, except after a cut.
        let written = trial.results[2].toSlice()
        var kept: u32
        for i in cast(u64, OutputWidth * OutputHeight)
        {
            let bytes = Gpu.readTexel(Upscaler.WeightFormat, written.buffer, i)
            let confidence = Shading.unpackUpscaleWeight([bytes[0], bytes[2]], Upscaler.MaxWeight)
            kept += confidence > 1 ? 1 : 0
        }

        Swag.require((kept > OutputWidth * OutputHeight / 2) == (isTemporal and kind != 12 and kind != 10), Format.toString("% texels of kind % have a history", kept, kind))
    }
}

// A continuous diagonal keeps its uncovered side clear and shares the crossing
// texels between both sides. A point has no edge to reconstruct in that way.
#test
{
    const Source = 12_u32
    const Target = Source * 2
    for kind in 3
    {
        var texels: [Source * Source] Shading.F32x4
        for ref texel, index in texels
        {
            let x = cast(u32, index % Source)
            let y = cast(u32, index / Source)
            let u = kind == 1 ? Source - 1 - x : x
            let covered = kind == 2 ? (x == 5 and y == 6) : y > u
            deref texel = covered ? cast(Shading.F32x4, [4, 2, 0.5, 1]) : [0, 0, 0, 0]
        }

        var trial: StageTrial
        trial.addTexture(Source, Source, .Rgba32Float, texels)
        trial.addImage(Target, Target, Upscaler.OutputFormat)
        trial.run!{Shading.UpscalePush}(Upscaler.shaders(false), {width: Target, height: Target}, func(push, tables)
        {
            push.color       = tables[0]
            push.destination = tables[1]
        }, [3, 3, 1])

        let result = cast([*] const Shading.F32x4, trial.results[0].toSlice().buffer)
        if kind == 2
        {
            let near = result[11 * Target + 11].w
            Swag.require(near > 0.1 and near < 0.35)
            continue
        }

        for y in 5 until 20
        {
            let x = kind == 1 ? Target - y - 1 : y
            Swag.require(Swag.vecAll(result[y * Target + x] == cast(Shading.F32x4, [0, 0, 0, 0])))
            Swag.require(Swag.vecAll(result[(y + 1) * Target + x] == cast(Shading.F32x4, [2, 1, 0.25, 0.5])))
        }
    }
}
