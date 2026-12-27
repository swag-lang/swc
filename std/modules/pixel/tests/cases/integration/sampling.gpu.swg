#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var backend        = expect RenderGpu.create(device)
    let gpu: IRenderer = ref backend
    var context        = expect gpu.createContext(null, 192, 160)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()
    for scale in [1.0_f32, 1.25, 1.5, 2.0]
    {
        let expected = renderSamplingScene(reference, scale)

        let actual = renderSamplingScene(gpu, scale)

        // Interpolation and alpha blending round on both backends. The existing four-fetch
        // shader differs by up to three channel levels; no outlier pixels are allowed.
        Testing.assertImagesNear(ref expected, ref actual, "sampling.vulkan", {maxChannelDelta: 3})
    }

    for scale in [1.0_f32, 2.0]
    {
        let planarExpected = renderPlanarSamplingScene(reference, scale)
        let planarActual   = renderPlanarSamplingScene(gpu, scale)
        Testing.assertImagesNear(ref planarExpected, ref planarActual, "sampling.vulkan.planar", {maxChannelDelta: 3})
    }

    Swag.require(device.stats().validationMessages == 0)
}
