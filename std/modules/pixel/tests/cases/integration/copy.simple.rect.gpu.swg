#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var cpuPainter: Painter
    paintCopyRectScene(ref cpuPainter)
    var expected = renderCpu(CopyRectWidth, CopyRectHeight, ref cpuPainter)

    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, CopyRectWidth, CopyRectHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    gpu.begin(context)
    var target = gpu.createRenderTarget(CopyRectWidth, CopyRectHeight)
    defer gpu.deleteRenderTarget(ref target)
    gpu.bindRenderTarget(ref target)

    var painter = Painter.create(gpu)
    paintCopyRectScene(ref painter)
    expect gpu.draw(ref painter)
    expect gpu.draw(ref painter)

    var actual = gpu.readRenderTarget(ref target, 0, 0, CopyRectWidth, CopyRectHeight)
    Swag.require(hashImage(ref actual) == hashImage(ref expected))
    Testing.assertImagesNear(ref expected, ref actual, "copy.simple.rect.ogl", {maxChannelDelta: 0})
    Console.println("copy-simple gpu-checksum=", hashImage(ref actual))
    gpu.unbindRenderTarget()
    gpu.end()
    Swag.require(device.stats().validationMessages == 0)
}
