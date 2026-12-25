#global internal

using Core

private const SceneWidth  = ScreenScene.Width
private const SceneHeight = ScreenScene.Height

// The ambient occlusion and the shadow of a sun traced through a scene, in software and with ray queries.
#test
{
    for kind in 4_u32
    {
        let device = TracedTwins.open(kind & 1 != 0)
        defer CpuDevice.close(device)
        var twins        = TracedTwins.create(device, kind >= 2)
        let gpu: IDevice = device
        for scale in 1 to 2_u32 where scale == 1 or kind < 2
        {
            let scene   = ScreenScene.create(scale == 2)
            let view    = twins.buffer([scene.view])
            let depth   = twins.texture(SceneWidth, SceneHeight, .R32Float, scene.depth.toSlice())
            let normals = twins.texture(SceneWidth, SceneHeight, .Rgba32Float, scene.normals.toSlice())
            let width   = SceneWidth / scale
            let height  = SceneHeight / scale
            let size    = width | (height << 16)

            let occlusion = ScreenSpaceLighting.tracedOcclusionSource()
            let open      = twins.compare!{Shading.TracedOcclusionPush}(ScreenSpaceLighting.tracedOcclusionShaders(gpu, occlusion), {scene: twins.trace, view: view, depth: depth, normals: normals, radius: 1.5, size: size, falloff: 0.6, rays: 2 | (scale << 8)}, func(push: *Shading.TracedOcclusionPush, image: u32)
            {
                push.destination = image
            }, width, height, 2e-3)
            requireBoth(open.toSlice())

            let shadow = ScreenSpaceLighting.tracedShadowSource()
            let toward = Shading.normalize([0.6, 1, 0.4])
            let lit    = twins.compare!{Shading.TracedShadowPush}(ScreenSpaceLighting.tracedShadowShaders(gpu, shadow), {scene: twins.trace, view: view, depth: depth, normals: normals, size: size, rays: 3 | (scale << 8), reach: 40, toward: [toward.x, toward.y, toward.z, scale == 1 ? 0.05_f32 : 0]}, func(push: *Shading.TracedShadowPush, image: u32)
            {
                push.destination = image
            }, width, height, 2e-3)
            requireBoth(lit.toSlice())
        }
    }
}

// Requires texels that see everything, others that see nothing, and some between, in the last channel.
private func requireBoth(texels: [..] const f32)
{
    var none, some, all: u32
    for i in texels.count / 4
    {
        let value = texels[i * 4 + 3]
        none += value < 0.01 ? 1_u32 : 0
        all  += value > 0.99 ? 1_u32 : 0
        some += value > 0.05 and value < 0.95 ? 1_u32 : 0
    }

    Swag.require(none > 10 and some > 30 and all > 200, Format.toString("% texels without light, % between, % with all of it", none, some, all))
}
