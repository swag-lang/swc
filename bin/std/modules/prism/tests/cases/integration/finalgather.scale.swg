#global private

// Share of the history image whose temporal pass kept more than two frames of samples.
func accumulatedScreenShare(gpu: IDevice, graph: *const RenderGraph, name: string)->f32
{
    for resource in graph.resources where resource.name == name and not resource.previous and resource.texture.isValid()
    {
        let state       = expect gpu.readTexture({resource.texture})
        var accumulated = 0_u64
        for y in state.height
        {
            for x in state.width where texelAt(state, x, y).x > 2
            {
                accumulated += 1
            }
        }

        return cast(f32, accumulated) / (cast(f32, state.width) * state.height)
    }

    return 0
}

// Keep the lighting and output accumulation across render-scale changes at a fixed camera and
// output size, including a return to the native render size and the next scale down.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or
       not GlobalIllumination.isSupported(gpu) or
       not Upscaler.supports(gpu.features())
    {
        return
    }

    let scene = expect Scene.load(testFixturePath("arcade-glow.glb"))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .High})
    renderer.settings.resolution.targetMs  = 0     // Force each scale through the dynamic renderer without following the clock.
    renderer.settings.autoExposure.enabled = false
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 193, height: 145})
    defer gpu.destroyTarget(target)

    renderer.setRenderScale(0.75)
    for 12
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let histories = ["gather history length", "ambient occlusion history length", "reflection history length", "traced reflections history length", "upscale weights"]
    var warm: [5] f32
    for name, index in histories
    {
        warm[index] = accumulatedScreenShare(gpu, ref renderer.graph, name)
        Swag.require(warm[index] > 0, name)
    }

    for scale in [0.5_f32, 1, 0.85]
    {
        let previousWidth = renderer.temporal.width
        renderer.setRenderScale(scale)
        expect renderer.render(ref world, camera, target, {})
        Swag.require(renderer.temporal.width != previousWidth and renderer.temporal.outputValid)

        for name, index in histories
        {
            let accumulated = accumulatedScreenShare(gpu, ref renderer.graph, name)
            Swag.check(accumulated > warm[index] * 0.5, Format.toString("% at scale % retains a share of % (was %)", name, scale, accumulated, warm[index]))
        }
    }

    // With spatial upscaling, temporal AA still accumulates on the changing render grid.
    renderer.settings.resolution.upscaling = .Spatial
    for 8
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let before = accumulatedScreenShare(gpu, ref renderer.graph, "anti-aliasing samples")
    Swag.require(before > 0.5)
    for scale in [0.6_f32, 1]
    {
        renderer.setRenderScale(scale)
        expect renderer.render(ref world, camera, target, {})
        Swag.check(accumulatedScreenShare(gpu, ref renderer.graph, "anti-aliasing samples") > before * 0.5)
    }
}
