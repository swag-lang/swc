#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux

using Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var backend = expect RenderGpu.create(device)
    let renderer: IRenderer = ref backend
    var context = expect renderer.createContext(null, 64, 64)
    defer renderer.deleteContext(ref context)
    renderer.setCurrentContext(context)
    renderer.init()
    assertFractionalSourceScene(renderFractionalSourceScene(renderer))
    for factor in [2, 3]
    {
        assertResolvePaddingScene(renderResolvePaddingScene(renderer, factor))
    }

    Swag.require(device.stats().validationMessages == 0)
}
