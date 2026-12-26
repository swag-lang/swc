#global private

using Core, Core.Math, Pixel, Prism.Vulkan

// Wide white panels keep the total emitting area large. A rare hit on a
// red pin light must not paint the neutral floor in isolated red squares.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice({shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or
       not GlobalIllumination.isSupported(gpu) or
       not Upscaler.supports(gpu.features())
    {
        return
    }

    var scene = expect Scene.load(testFixturePath("hall-pin.glb"))
    scene.materials[5].emissive         = {1, 0.02, 0.02}
    scene.materials[6].emissive         = {1, 1, 1}
    scene.materials[6].emissiveStrength = 6
    for ref node in scene.nodes where node.mesh == 6
    {
        node.scale = {0.7, 0.002, 0.7}
    }

    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .High})
    renderer.settings.resolution.dynamic   = false
    renderer.settings.environmentIntensity = 0
    renderer.settings.solarSky.enabled     = false
    renderer.settings.toneMapper           = .PbrNeutral
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 640, height: 360})
    defer gpu.destroyTarget(target)
    for 97
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let image = expect gpu.readTarget(target)
    var sum, squares, light: f32
    const Left   = 242
    const Top    = 248
    const Width  = 156
    const Height = 76
    for y in Top until Top + Height
    {
        for x in Left until Left + Width
        {
            let pixel = image.pixelColor(x, y)
            let tint  = cast(f32, pixel.r) - cast(f32, pixel.g)
            sum     += tint
            squares += tint * tint
            light   += cast(f32, pixel.g)
        }
    }

    const Area = cast(f32, Width * Height)
    let mean     = sum / Area
    let variance = squares / Area - mean * mean
    Console.printf("mixed emitters: floor tint %, variance %, green %\n", mean, variance, light / Area)
    Swag.check(variance < 625, "isolated red patches cover the floor between the plinths")
    Swag.check(mean > 5 and light / Area > 40, "the floor lost the red or white light")
}
