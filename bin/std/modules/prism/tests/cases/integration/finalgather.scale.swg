#global private

// Keep the diffuse accumulation across render-scale changes at a fixed camera and output size.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or not GlobalIllumination.isSupported(gpu) or not Upscaler.supports(gpu.features())
    {
        return
    }

    let scene = expect Scene.load(testFixturePath("arcade-glow.glb"))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .High})
    renderer.settings.resolution.dynamic = false
    renderer.settings.autoExposure.enabled = false
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 193, height: 145})
    defer gpu.destroyTarget(target)

    renderer.setRenderScale(0.75)
    for 12
    {
        expect renderer.render(ref world, camera, target, {})
    }

    for scale in [0.5_f32, 0.875]
    {
        let previousWidth = renderer.temporal.width
        renderer.setRenderScale(scale)
        expect renderer.render(ref world, camera, target, {})
        Swag.require(renderer.temporal.width != previousWidth and renderer.temporal.outputValid)

        let graph = ref renderer.graph
        var found = false
        for resource in graph.resources where resource.name == "gather history length" and not resource.previous
        {
            let state = expect gpu.readTexture({resource.texture})
            var accumulated = 0
            for y in state.height
            {
                for x in state.width
                {
                    if texelAt(state, x, y).x > 2
                    {
                        accumulated += 1
                    }
                }
            }

            Swag.require(accumulated > state.width * state.height / 4, "changing render scale restarted diffuse accumulation")
            found = true
            break
        }
        Swag.require(found)
    }
}
