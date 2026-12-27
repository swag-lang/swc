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
    var context        = expect gpu.createContext(null, GradientUploadTestWidth, GradientUploadTestHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()

    let expected = renderGradientUploadScene(reference)
    let actual   = renderGradientUploadScene(gpu)
    Testing.assertRenderersAgree(ref expected, ref actual, "gradient.upload.vulkan", {maxChannelDelta: 3})
    Swag.require(device.stats().validationMessages == 0)
}
