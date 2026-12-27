#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

// A paintAlpha layer must restore Alpha blending before translucent drawing resumes on its parent.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Width  = 16
    const Height = 16
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, Width, Height)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var surface = gpu.createRenderTarget(Width, Height)
    defer gpu.deleteRenderTarget(ref surface)
    var layer = gpu.createRenderTarget(Width, Height)
    defer gpu.deleteRenderTarget(ref layer)

    let background  = Color.fromArgb(255_u8, 32_u8, 64_u8, 96_u8)
    let translucent = Color.fromArgb(128_u8, 240_u8, 40_u8, 10_u8)
    var painter     = Painter.create(gpu)
    painter.begin()
    painter.bindRenderTarget(ref surface)
    painter.setColorMaskFull()
    painter.clear(background)
    painter.setBlendingMode(.Alpha)
    painter.bindRenderTarget(ref layer, true)
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.fillRect({0, 0, 12, 12}, Color.fromArgb(128_u8, 20_u8, 120_u8, 220_u8))
    painter.unbindRenderTarget()

    // No explicit blend setter here: popState after the alpha replay must restore the saved mode.
    painter.fillRect({2, 2, 8, 8}, translucent)
    painter.unbindRenderTarget()
    painter.end()
    expect gpu.draw(ref painter)
    let actual = gpu.readRenderTarget(ref surface, 0, 0, Width, Height)

    var expectedPainter: Painter
    expectedPainter.begin()
    expectedPainter.setColorMaskFull()
    expectedPainter.clear(background)
    expectedPainter.setBlendingMode(.Alpha)
    expectedPainter.fillRect({2, 2, 8, 8}, translucent)
    expectedPainter.end()
    let expected = renderCpu(Width, Height, ref expectedPainter)
    Testing.assertImagesNear(ref expected, ref actual, "state.restore.paint-alpha", {maxChannelDelta: 2})
    gpu.end()
    Swag.require(device.stats().validationMessages == 0)
}
