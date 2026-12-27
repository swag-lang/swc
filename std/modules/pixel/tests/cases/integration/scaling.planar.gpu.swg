#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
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
            let expected = renderScaledFrame(reference, scale, mode)
            let actual   = renderScaledFrame(gpu, scale, mode)
            let label    = Format.toString("scaling.parity.frame.vulkan.%.%", mode == .Linear ? "linear" : "pixel", cast(s32, scale * 100))
            Testing.assertRenderersAgree(ref expected, ref actual, label.toString())
        }
    }

    Swag.require(device.stats().validationMessages == 0)
}
