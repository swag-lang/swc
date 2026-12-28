#global internal

using Core

const SceneWidth  = ScreenScene.Width
const SceneHeight = ScreenScene.Height

// The passes that read a view and the G-buffer, for the two kinds of projection.
#test
{
    for isOrthographic in [false, true]
    {
        let scene = ScreenScene.create(isOrthographic)
        let views: [1] Shading.ScreenView = [scene.view]
        Swag.require(scene.depth[0] < 1 and (scene.depth[SceneWidth * SceneHeight - 1] == 1) == not isOrthographic)

        for scale in 1_u32 to 2
        {
            var trial: StageTrial
            let size:  Shading.U32x2 = [SceneWidth / scale, SceneHeight / scale]
            trial.add(views)
            trial.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
            trial.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.normals.toSlice())
            trial.addImage(size.x, size.y, .Rgba32Float)
            trial.run!{Shading.GuidePush}(ScreenSpaceLighting.GuideShaders, {size: size, scale: scale}, func(push: *Shading.GuidePush, tables: [..] const u32)
            {
                push.view        = tables[0]
                push.depth       = tables[1]
                push.normals     = tables[2]
                push.destination = tables[3]
            }, [12, 8, 1])
        }

        for scale in 1_u32 to 2
        {
            var occlusion: StageTrial
            let size:      Shading.U32x2 = [SceneWidth / scale, SceneHeight / scale]
            occlusion.add(views)
            occlusion.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
            occlusion.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.normals.toSlice())
            occlusion.addImage(size.x, size.y, .Rgba16Float)
            occlusion.run!{Shading.GtaoPush}(ScreenSpaceLighting.GtaoShaders, {size: size, scale: scale, slices: 2, steps: 4, radius: 0.5, falloff: 0.4, power: 1.5}, func(push: *Shading.GtaoPush, tables: [..] const u32)
            {
                push.view        = tables[0]
                push.depth       = tables[1]
                push.normals     = tables[2]
                push.destination = tables[3]
            }, [12, 8, 1])
        }

        var shadow: StageTrial
        shadow.add(views)
        shadow.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
        shadow.addImage(SceneWidth, SceneHeight, .Rg16Float)
        let light = Shading.normalize([0.6, 0.5, -0.4])
        let push  = Shading.ContactShadowPush{size: [SceneWidth, SceneHeight], scale: 1, samples: 16, directionX: light.x, directionY: light.y, directionZ: light.z, maxDistance: 0.6, thickness: 0.05, strength: 0.8}
        shadow.run!{Shading.ContactShadowPush}(ScreenContactShadows.shaders(), push, func(push: *Shading.ContactShadowPush, tables: [..] const u32)
        {
            push.view        = tables[0]
            push.depth       = tables[1]
            push.destination = tables[2]
        }, [12, 8, 1])

        var dark: u32
        for value, i in Swag.makeSlice(cast([*] const f32, shadow.results[1].toSlice().buffer), SceneWidth * SceneHeight * 2)
        {
            dark += i % 2 == 0 and value < 0.5 ? 1 : 0
        }

        Swag.require(dark > 20)

        // The history of the frame before, then the one of another scene.
        for isCut in [false, true]
        {
            var previous: Array!{f32}
            for depth in scene.previous
            {
                previous.add(isCut ? depth * 1.5 : depth)
            }

            let unknown = 5_f32
            var cut: StageTrial
            cut.add(views)
            cut.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
            cut.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.motion.toSlice())
            cut.addTexture(SceneWidth, SceneHeight, .R32Float, previous.toSlice())
            cut.addImage(1, 1, .R32Float, Swag.makeSlice(cast(*const u8, ref unknown), 4))
            cut.run!{Shading.CutPush}(ScreenSpaceLighting.CutShaders, {depthTolerance: 0.1}, func(push: *Shading.CutPush, tables: [..] const u32)
            {
                push.view          = tables[0]
                push.depth         = tables[1]
                push.motion        = tables[2]
                push.previousDepth = tables[3]
                push.destination   = tables[4]
            })

            let flag = cast([*] const f32, cut.results[1].toSlice().buffer)
            Swag.require((flag[0] == 1) == isCut)
        }
    }
}

// The copy of the opaque color, of which the image is larger than what is copied.
#test
{
    let scene = ScreenScene.create()
    var trial: StageTrial
    trial.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.normals.toSlice())
    trial.addImage(SceneWidth, SceneHeight, .Rgba16Float)
    trial.run!{Shading.OpaqueCopyPush}(ScreenSpaceLighting.OpaqueCopyShaders, {size: [90, 61]}, func(push: *Shading.OpaqueCopyPush, tables: [..] const u32)
    {
        push.color       = tables[0]
        push.destination = tables[1]
    }, [12, 8, 1])
}

// The levels of the hierarchical depth: the first four from a depth, then two more from a level whose size is odd.
#test
{
    let scene = ScreenScene.create()
    let views: [1] Shading.ScreenView = [scene.view]
    var drawn: Array!{Shading.U32x2}
    for depth, i in scene.depth
    {
        drawn.add([7, i % 5 == 0 ? cast #bit (u32, depth * 0.9) : 0xFFFFFFFF])
    }

    for kind in 3_u32
    {
        let isFirst = kind != 2
        let read:   Shading.U32x2 = isFirst ? cast(Shading.U32x2, [SceneWidth, SceneHeight]) : cast(Shading.U32x2, [13, 7])
        let size:   Shading.U32x2 = isFirst ? cast(Shading.U32x2, [64, 32]) : cast(Shading.U32x2, [7, 4])
        var ranges: Array!{Shading.F32x2}
        for i in 13 * 7
        {
            ranges.add([scene.depth[i * 60] * 0.5, scene.depth[i * 60]])
        }

        var trial: StageTrial
        trial.add(views)
        trial.add(drawn.toSlice())
        trial.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
        trial.addImage(SceneWidth, SceneHeight, .R32Float)
        trial.addImage(13, 7, .Rg32Float, Swag.makeSlice(cast([*] const u8, ranges.toSlice().buffer), 13 * 7 * 8))
        for level in 4_u32
        {
            trial.addImage(Math.max(size.x >> level, 1), Math.max(size.y >> level, 1), .Rg32Float)
        }

        // The culling reads a buffer where the lighting writes an image.
        let push = Shading.HzbPush{level: isFirst ? 0 : 4, levels: isFirst ? 4 : 2, sourceSize: read, size: size, samples: kind}
        let set  = func(push: *Shading.HzbPush, tables: [..] const u32)
        {
            push.view   = tables[0]
            push.depth  = tables[2]
            push.linear = push.samples == 1 ? tables[1] : tables[3]
            push.source = tables[4]
            for i in 4
            {
                push.destination[i] = tables[5 + i]
            }
        }

        if kind == 1
        {
            trial.run!{Shading.HzbPush}(Renderer.OcclusionPyramidShaders, push, set, [8, 4, 1])
        }
        else
        {
            trial.run!{Shading.HzbPush}(ScreenSpaceLighting.HzbShaders, push, set, [8, 4, 1])
        }
    }
}

// Every compact depth texel covers its full raster footprint, including the last row
// and column when an odd mip folds the edge into its last texel.
#test
{
    func rasterRanges(depth: [..] const f32, width, height, level: u32, layout: HzbLayout)->Array!{Shading.F32x2}
    {
        let size = layout.levelSize(level)
        let span = HzbLayout.span(level)
        var ranges: #returntype
        for y in size.height
        {
            let fromY = Math.min(y * span, height - 1)
            let toY   = y + 1 == size.height ? height : Math.min(Math.max(fromY + 1, (y + 1) * span), height)
            for x in size.width
            {
                let fromX = Math.min(x * span, width - 1)
                let toX   = x + 1 == size.width ? width : Math.min(Math.max(fromX + 1, (x + 1) * span), width)
                var range: Shading.F32x2 = [1, 0]
                for iy in fromY until toY
                {
                    for ix in fromX until toX
                    {
                        let value = depth[iy * width + ix]
                        range = [Math.min(range.x, value), Math.max(range.y, value)]
                    }
                }

                ranges.add(range)
            }
        }

        return ranges
    }

    const Sizes: [4] [2] u32 = [[137, 73], [137, 1], [1, 73], [1, 1]]
    for size in Sizes
    {
        let width  = size[0]
        let height = size[1]
        let layout = HzbLayout.forCulling(width, height)
        var depth: Array!{f32}
        for i in width * height
        {
            depth.add(cast(f32, (i * 73 + 17) % 97 + 1) / 100)
        }

        depth[depth.count - 1] = 1
        var level = 0_u32
        while level < layout.levels
        {
            let levels = layout.cullingBatch(level)
            let sizeOfFirst = layout.levelSize(level)
            var trial: StageTrial
            trial.addTexture(width, height, .R32Float, depth.toSlice())
            var push = Shading.HzbPush{level: level, levels: levels, size: [sizeOfFirst.width, sizeOfFirst.height], sourceSize: [width, height], samples: 1}
            if level
            {
                let source = layout.levelSize(level - 1)
                let ranges = rasterRanges(depth.toSlice(), width, height, level - 1, layout)
                let bytes  = Swag.makeSlice(cast([*] const u8, ranges.toSlice().buffer), ranges.count * #sizeof(Shading.F32x2))
                trial.addImage(source.width, source.height, .Rg32Float, bytes)
                push.sourceSize = [source.width, source.height]
            }
            else
            {
                trial.addImage(1, 1, .Rg32Float)
            }

            for i in levels
            {
                let output = layout.levelSize(level + i)
                trial.addImage(output.width, output.height, .Rg32Float)
            }

            trial.run!{Shading.HzbPush}(Renderer.OcclusionPyramidShaders, push, func(push: *Shading.HzbPush, tables: [..] const u32)
            {
                push.depth  = tables[0]
                push.source = tables[1]
                for i in push.levels
                {
                    push.destination[i] = tables[i + 2]
                }
            }, [(sizeOfFirst.width + 7) / 8, (sizeOfFirst.height + 7) / 8, 1])

            for i in levels
            {
                let expected = rasterRanges(depth.toSlice(), width, height, level + i, layout)
                let bytes = Swag.makeSlice(cast([*] const u8, expected.toSlice().buffer), expected.count * #sizeof(Shading.F32x2))
                Swag.require(Slice.equals(trial.results[i + 1].toSlice(), bytes),
                    Format.toString("compact % x %, level %", width, height, level + i))
            }

            level += levels
        }
    }
}

// A compact mip can fold two streaming tiles onto a single edge texel. Both tiles keep
// conservative depth bounds, including when a tile reduces several mip texels.
#test
{
    const Ranges: [2] Shading.F32x2 = [[0.1, 0.4], [0.2, 0.9]]
    for side in [1_u32, 2]
    {
        let columns = (3 + side - 1) / side
        var trial: StageTrial
        trial.addEmpty(columns * #sizeof(Shading.F32x2))
        trial.addTexture(2, 1, .Rg32Float, Ranges)
        let constants = Shading.StreamingDepthPush{tables: [0, 0x10002, 0, 1], size: [3, 1, side, columns]}
        trial.run!{Shading.StreamingDepthPush}(StreamingOcclusion.DepthShaders, constants, func(push: *Shading.StreamingDepthPush, tables: [..] const u32)
        {
            push.tables.x = tables[1]
            push.tables.z = tables[0]
        }, [side == 1 ? 1 : columns, 1, 1])

        let ranges = cast([*] const Shading.F32x2, trial.results[0].toSlice().buffer)
        let first = side == 1 ? Ranges[0] : cast(Shading.F32x2, [0.1, 0.9])
        Swag.require(not Swag.vecAny(ranges[0] != first))
        for i in 1 until columns
        {
            Swag.require(not Swag.vecAny(ranges[i] != Ranges[1]))
        }
    }
}

// The temporal anti-aliasing, without a history, then with one, then with transparent surfaces before a cut or not.
#test
{
    for kind in 10_u32
    {
        let scene = ScreenScene.create(kind >= 5)
        let views:  [1] Shading.ScreenView = [scene.view]
        var random: Random.Generator
        var colors, opaques, history, samples: Array!{Shading.F32x4}
        var masks:  Array!{f32}
        for normal, i in scene.normals
        {
            // Thin bright lines, on a picture that has some noise.
            let isLine  = i % 37 == 0 or i / SceneWidth == 20
            let light   = (isLine ? 6.0_f32 : 0.3 + normal.y) * random.nextF32(0.9, 1.1)
            let color: Shading.F32x4 = [light * normal.x, light * 0.7, light * normal.z, 1]
            let isGlass = i % SceneWidth > 50
            colors.add(color)
            opaques.add(isGlass ? color * 0.6 : color)
            history.add(color * random.nextF32(0.8, 1.2))
            samples.add([random.nextF32(1, 60), i % 3 == 0 ? random.nextF32() : 0, light * 0.5, i % 6 == 0 ? 1.0_f32 : 0])
            masks.add(isGlass ? random.nextF32() : 0)
        }

        var flags = Shading.AntiAliasingFlags.None
        switch kind % 5
        {
        case 1: flags = .HistoryValid
        case 2: flags = .Reactive
        case 3: flags = .HistoryValid | .Reactive | .PreviousReactive
        case 4: flags = .HistoryValid | .Reactive | .CutTested
        }

        let isCut: [1] f32 = [1]
        var trial: StageTrial
        trial.add(views)
        trial.addTexture(SceneWidth, SceneHeight, .Rgba32Float, colors.toSlice())
        trial.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
        trial.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.motion.toSlice())
        trial.addTexture(SceneWidth, SceneHeight, .Rgba32Float, history.toSlice())
        trial.addTexture(SceneWidth, SceneHeight, .R32Float, scene.previous.toSlice())
        trial.addTexture(1, 1, .R32Float, isCut)
        trial.addTexture(SceneWidth, SceneHeight, .Rgba32Float, opaques.toSlice())
        trial.addTexture(SceneWidth, SceneHeight, .R32Float, masks.toSlice())
        trial.addTexture(SceneWidth, SceneHeight, .Rgba32Float, samples.toSlice())
        trial.addImage(SceneWidth, SceneHeight, .Rgba16Float)
        trial.addImage(SceneWidth, SceneHeight, .Rgba16Float)
        trial.addImage(SceneWidth, SceneHeight, .R32Float)
        let push = Shading.AntiAliasingPush{blend: 0.1, clipGamma: 1.2, depthTolerance: 0.05, flags: flags, response: 2, lockDecay: 0.125}
        trial.run!{Shading.AntiAliasingPush}(ScreenSpaceLighting.TaaShaders, push, func(push: *Shading.AntiAliasingPush, tables: [..] const u32)
        {
            push.view          = tables[0]
            push.color         = tables[1]
            push.depth         = tables[2]
            push.motion        = tables[3]
            push.history       = tables[4]
            push.previousDepth = tables[5]
            push.cut           = tables[6]
            push.opaque        = tables[7]
            push.reactive      = tables[8]
            push.samples       = tables[9]
            push.destination   = tables[10]
            push.samplesOut    = tables[11]
            push.reactiveOut   = tables[12]
        }, [12, 8, 1])
    }
}
