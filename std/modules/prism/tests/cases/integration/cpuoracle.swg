#global private

using Core, Core.Math, Gpu.Vulkan

// Development oracle: renders the fixtures of the CPU device exploration on the Vulkan device, to
// compare them by hand with the CPU images. It records `scratch/vulkan.<name>.png` and never checks
// them, since a GPU image is not a golden. The store of the pictures accepts the Release
// configuration only.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    #static if #cfg != "release"
    {
        return
    }

    let device = openTestDevice({validation: false, shaderFallbacks: false})
    defer Memory.delete(device)
    let gpu: Prism.IDevice = device

    for name in ["cube", "transparency-lighting", "transparency-mask", "forge-mirror", "salon-cove", "dye-ocean"]
    {
        var scene    = expect Prism.Scene.load(testFixturePath(Format.toString("%.glb", name)))
        var renderer = expect Prism.Renderer.create(gpu, {brdfTableSize: 64, brdfTableSamples: 128})
        with ref renderer.settings
        {
            .samples                    = 1
            .toneMapper                 = .Clamp
            .exposure                   = {0.5}
            .solarSky.enabled           = false
            .screenSpace.enabled        = name != "cube"
            .globalIllumination.enabled = name != "cube"
            .shadows.enabled            = name != "cube"
            .headlight                  = name == "cube" ? 0 : 1
            .contactShadows.enabled     = false
            .volumetricFog.enabled      = false
            .autoExposure.enabled       = false
            .bloom.intensity            = 0
            .gpuOcclusion               = false
            .gpuShadowCulling           = false
        }

        expect renderer.upload(ref scene)
        var world: Prism.RenderWorld
        world.extract(ref scene)
        var camera: Prism.OrbitCamera
        discard camera.fitScene(ref scene)
        let target = expect gpu.createTarget({width: 96, height: 96})
        for _ in 4
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        var image = expect Prism.readTarget(gpu, target)
        gpu.destroyTarget(target)
        Pixel.Testing.assertImageGolden(ref image, Format.toString("scratch/vulkan.%", name), {maxChannelDelta: 255, maxDifferentPixels: 100000})
    }
}
