#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

internal func assertScaledVulkanParity(scene: func||(IRenderer, f32, InterpolationMode)->Image, name: string)
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, ScaledTargetWidth, ScaledTargetHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()

    for mode in [InterpolationMode.Linear, .Pixel]
    {
        for scale in PictureScales
        {
            let expected = scene(reference, scale, mode)
            let actual   = scene(gpu, scale, mode)
            let label    = Format.toString("scaling.parity.%.vulkan.%.%", name, mode == .Linear ? "linear" : "pixel", cast(s32, scale * 100))
            Testing.assertRenderersAgree(ref expected, ref actual, label.toString())
        }
    }

    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test { assertScaledVulkanParity(ref renderScaledFrame, "frame") }

#[Swag.TestTag("integration.renderer.vulkan")]
#test { assertScaledVulkanParity(ref renderScaledPicture, "picture") }

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    for scale in [0.47_f32, 0.31, 0.19]
    {
        let scene: RenderParityScene = func|scale|(renderer: IRenderer)->Image => renderReducedPhoto(renderer, scale)
        let label = Format.toString("scaling.parity.photo.vulkan.%", cast(s32, scale * 100))
        assertVulkanSceneParity(scene, label.toString(), ScaledTargetWidth, ScaledTargetHeight)
    }
}
