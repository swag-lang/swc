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
            var twins: ShaderTwins
            let size:  Shading.U32x2 = [SceneWidth / scale, SceneHeight / scale]
            twins.tolerance = 1e-5
            twins.add(views)
            twins.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
            twins.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.normals.toSlice())
            twins.addImage(size.x, size.y, .Rgba32Float)
            twins.compareScreen!{Shading.GuidePush}("guide.comp", ScreenSpaceLighting.GuideSource, {size: size, scale: scale}, func(push: *Shading.GuidePush, tables: [..] const u32)
            {
                push.view        = tables[0]
                push.depth       = tables[1]
                push.normals     = tables[2]
                push.destination = tables[3]
            }, [12, 8, 1])
        }

        for scale in 1_u32 to 2
        {
            var occlusion: ShaderTwins
            let size:      Shading.U32x2 = [SceneWidth / scale, SceneHeight / scale]
            occlusion.tolerance = 2e-3
            occlusion.add(views)
            occlusion.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
            occlusion.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.normals.toSlice())
            occlusion.addImage(size.x, size.y, .Rgba16Float)
            occlusion.compareScreen!{Shading.GtaoPush}("gtao.comp", ScreenSpaceLighting.GtaoSource, {size: size, scale: scale, slices: 2, steps: 4, radius: 0.5, falloff: 0.4, power: 1.5}, func(push: *Shading.GtaoPush, tables: [..] const u32)
            {
                push.view        = tables[0]
                push.depth       = tables[1]
                push.normals     = tables[2]
                push.destination = tables[3]
            }, [12, 8, 1])
        }

        var shadow: ShaderTwins
        shadow.add(views)
        shadow.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
        shadow.addImage(SceneWidth, SceneHeight, .Rg16Float)
        shadow.tolerance = 1e-3
        let light = Shading.normalize([0.6, 0.5, -0.4])
        let push  = Shading.ContactShadowPush{size: [SceneWidth, SceneHeight], scale: 1, samples: 16, directionX: light.x, directionY: light.y, directionZ: light.z, maxDistance: 0.6, thickness: 0.05, strength: 0.8}
        let glsl  = ScreenContactShadows.source()
        shadow.compare!{Shading.ContactShadowPush}({glslCompute: glsl, swagCompute: ScreenContactShadows.ShadowSwag, name: "contactshadow.comp"}, push, func(push: *Shading.ContactShadowPush, tables: [..] const u32)
        {
            push.view        = tables[0]
            push.depth       = tables[1]
            push.destination = tables[2]
        }, [12, 8, 1])

        var dark: u32
        for value, i in Swag.makeSlice(cast([*] const f32, shadow.swag[1].toSlice().buffer), SceneWidth * SceneHeight * 2)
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

            var cut: ShaderTwins
            cut.add(views)
            cut.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
            cut.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.motion.toSlice())
            cut.addTexture(SceneWidth, SceneHeight, .R32Float, previous.toSlice())
            cut.addImage(1, 1, .R32Float)
            cut.compareScreen!{Shading.CutPush}("cut.comp", ScreenSpaceLighting.CutSource, {depthTolerance: 0.1}, func(push: *Shading.CutPush, tables: [..] const u32)
            {
                push.view          = tables[0]
                push.depth         = tables[1]
                push.motion        = tables[2]
                push.previousDepth = tables[3]
                push.destination   = tables[4]
            })

            let flag = cast([*] const f32, cut.swag[1].toSlice().buffer)
            Swag.require((flag[0] == 1) == isCut)
        }
    }
}

// The copy of the opaque color, of which the image is larger than what is copied.
#test
{
    let scene = ScreenScene.create()
    var twins: ShaderTwins
    twins.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.normals.toSlice())
    twins.addImage(SceneWidth, SceneHeight, .Rgba16Float)
    twins.compareScreen!{Shading.OpaqueCopyPush}("opaquecopy.comp", ScreenSpaceLighting.OpaqueSource, {size: [90, 61]}, func(push: *Shading.OpaqueCopyPush, tables: [..] const u32)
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

        var twins: ShaderTwins
        twins.add(views)
        twins.add(drawn.toSlice())
        twins.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
        twins.addImage(SceneWidth, SceneHeight, .R32Float)
        twins.addImage(13, 7, .Rg32Float, Swag.makeSlice(cast([*] const u8, ranges.toSlice().buffer), 13 * 7 * 8))
        for level in 4_u32
        {
            twins.addImage(Math.max(size.x >> level, 1), Math.max(size.y >> level, 1), .Rg32Float)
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
            let glsl = Renderer.occlusionPyramidSource()
            twins.compare!{Shading.HzbPush}({glslCompute: glsl, swagCompute: Renderer.OcclusionPyramidSwag, name: "hzb.comp"}, push, set, [8, 4, 1])
        }
        else
        {
            twins.tolerance = 1e-6
            twins.compareScreen!{Shading.HzbPush}("hzb.comp", ScreenSpaceLighting.HzbSource, push, set, [8, 4, 1])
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
        var twins: ShaderTwins
        twins.tolerance = 1e-3
        twins.add(views)
        twins.addTexture(SceneWidth, SceneHeight, .Rgba32Float, colors.toSlice())
        twins.addTexture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
        twins.addTexture(SceneWidth, SceneHeight, .Rgba32Float, scene.motion.toSlice())
        twins.addTexture(SceneWidth, SceneHeight, .Rgba32Float, history.toSlice())
        twins.addTexture(SceneWidth, SceneHeight, .R32Float, scene.previous.toSlice())
        twins.addTexture(1, 1, .R32Float, isCut)
        twins.addTexture(SceneWidth, SceneHeight, .Rgba32Float, opaques.toSlice())
        twins.addTexture(SceneWidth, SceneHeight, .R32Float, masks.toSlice())
        twins.addTexture(SceneWidth, SceneHeight, .Rgba32Float, samples.toSlice())
        twins.addImage(SceneWidth, SceneHeight, .Rgba16Float)
        twins.addImage(SceneWidth, SceneHeight, .Rgba16Float)
        twins.addImage(SceneWidth, SceneHeight, .R32Float)
        let push = Shading.AntiAliasingPush{blend: 0.1, clipGamma: 1.2, depthTolerance: 0.05, flags: flags, response: 2, lockDecay: 0.125}
        twins.compareScreen!{Shading.AntiAliasingPush}("taa.comp", ScreenSpaceLighting.TaaSource, push, func(push: *Shading.AntiAliasingPush, tables: [..] const u32)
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
