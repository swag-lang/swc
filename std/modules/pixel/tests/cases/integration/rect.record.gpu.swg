#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

// A fast-path solid rectangle keeps identical pixels and batch metadata on the graphics renderer.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 16, 16)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    var target = gpu.createRenderTarget(16, 16)
    defer gpu.deleteRenderTarget(ref target)

    var painter = Painter.create(gpu)
    let color   = Color.fromArgb(255_u8, 41_u8, 129_u8, 203_u8)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.unbindRenderTarget()
    painter.end()
    expect gpu.draw(ref painter)

    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.fillRect({2, 3, 8, 6}, color)
    painter.unbindRenderTarget()
    painter.end()
    expect gpu.draw(ref painter)
    let actual = gpu.readRenderTarget(ref target, 0, 0, 16, 16)

    var expectedPainter: Painter
    expectedPainter.begin()
    expectedPainter.setColorMaskFull()
    expectedPainter.clear(Color.fromArgb(Argb.Zero))
    expectedPainter.fillRect({2, 3, 8, 6}, color)
    expectedPainter.end()
    let expected = renderCpu(16, 16, ref expectedPainter)
    Testing.assertImagesNear(ref expected, ref actual, "rect.record.ogl", {maxChannelDelta: 0})
    gpu.end()
    Swag.require(device.stats().validationMessages == 0)
}
