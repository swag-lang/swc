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
