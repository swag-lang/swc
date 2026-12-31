#global #[Swag.StrictSafety]
#global private

using Core, Gpu.Vulkan

// The only transmissive surface is blended. Its neutral shader must still copy the backdrop
// and use the authored transmission mask while the exact shader waits for a pipeline lane.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice({validation: true, shaderFallbacks: true})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: true})
    renderer.settings = cpuRenderSettings()
    renderer.settings.exposure = {1}
    renderer.settings.environmentIntensity = 0
    device.waitForShaderCooks()
    let lanes = device.pipelineConcurrency()
    device.setPipelineConcurrency(0)
    defer device.setPipelineConcurrency(lanes)

    var scene = texturedSquare({magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    var glass = Material{metallic: 0, roughness: 0, transmission: 1, alphaMode: .Blend}
    glass.setTexture(.Transmission, {texture: 0})
    scene.materials[0] = glass
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, emissive: {0, 0, 1}, visibleEmissionOnly: true})
    let mask: [8] u8 = [255, 0, 0, 255, 0, 0, 0, 255]
    scene.images.add(Pixel.Image.create(2, 1, .RGBA8, mask))
    var backdrop = primitiveOf(1)
    addQuad(ref backdrop, {-2, -2, -0.5}, {4, 0, 0}, {0, 4, 0})
    var parts: Array!{Primitive}
    parts.add(#move backdrop)
    placeMesh(ref scene, #move parts)

    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    let target = expect gpu.createTarget({width: 48, height: 32})
    defer gpu.destroyTarget(target)

    let primitive = ref renderer.primitives[0]
    let neutral = expect renderer.pipelineFor(primitive, .Transparent, false, false)
    let neutralKey = renderer.pipelines.key(neutral)
    Swag.require(neutralKey.features() & .Transmission and neutralKey.alphaMode() == .Blend)
    Swag.require(neutralKey.textureMask() == 0)
    let baked = Renderer.fallbackKeys(device.features().sampledDepth)
    Swag.require(baked.contains(neutralKey.fallback()))

    expect renderer.render(ref world, camera, target, {})
    Gpu.Diagnostics.waitForEssentialMaterialCooks(device)
    device.publishCompletedPipelines()
    expect renderer.render(ref world, camera, target, {})
    Swag.require(livePasses(ref renderer, "transmission copy") == 1 and livePasses(ref renderer, "transmission depth") == 0)
    let cold = expect Prism.readTarget(gpu, target)
    let transmitted = cold.pixelColor(18, 16).b
    let masked = cold.pixelColor(30, 16).b
    Swag.require(transmitted > 230 and masked < 180 and transmitted > masked + 60,
                 Format.toString("blue through the cold shader: transmitted %, masked %", transmitted, masked))
    let pending = expect renderer.pipelineFor(primitive, .Transparent, false, false)
    Swag.require(pending == neutral)

    device.setPipelineConcurrency(lanes)
    device.waitForShaderCooks()
    device.publishCompletedPipelines()
    let exact = expect renderer.pipelineFor(primitive, .Transparent, false, false)
    Swag.require(exact != neutral and renderer.pipelines.key(exact).textureMask() != 0)
    expect renderer.render(ref world, camera, target, {})
    let warm = expect Prism.readTarget(gpu, target)
    for x in [18, 30]
    {
        let a = cold.pixelColor(x, 16)
        let b = warm.pixelColor(x, 16)
        Swag.require(Math.abs(cast(s32, a.b) - b.b) <= 2)
    }
}
