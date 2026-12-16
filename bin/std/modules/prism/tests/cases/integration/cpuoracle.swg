#global private

using Core, Core.Math

// Development oracle: renders the cube of the CPU device tests on the Vulkan device, to compare it
// by hand with the CPU image. It records `scratch/vulkan.cube.png` and never checks it, since a
// GPU image is not a golden.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Prism.VulkanDevice.open({validation: false, shaderFallbacks: false})
    defer Memory.delete(device)
    let gpu: Prism.IDevice = device

    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    var renderer = expect Prism.Renderer.create(gpu, {brdfTableSize: 64, brdfTableSamples: 128})
    renderer.settings.samples                       = 1
    renderer.settings.toneMapper                    = .Clamp
    renderer.settings.exposure                      = {0.5}
    renderer.settings.solarSky.enabled              = false
    renderer.settings.screenSpace.enabled           = false
    renderer.settings.globalIllumination.enabled    = false
    renderer.settings.contactShadows.enabled        = false
    renderer.settings.volumetricFog.enabled         = false
    renderer.settings.autoExposure.enabled          = false
    renderer.settings.bloom.intensity               = 0
    renderer.settings.gpuOcclusion                  = false
    renderer.settings.gpuShadowCulling              = false
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var camera: Prism.OrbitCamera
    discard camera.fitScene(ref scene)
    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    for 4
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    var image = expect gpu.readTarget(target)
    Pixel.Testing.assertImageGolden(ref image, "scratch/vulkan.cube", {maxChannelDelta: 255, maxDifferentPixels: 100000})
}
