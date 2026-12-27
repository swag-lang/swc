#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

const BlendRestoreWidth  = 32
const BlendRestoreHeight = 24

func drawClipBlendSequence(painter: *Painter, mode: BlendingMode, overlay: Color)
{
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(255_u8, 32_u8, 64_u8, 96_u8))
    painter.setBlendingMode(mode)
    painter.startClippingRegion(.Set)
    painter.fillRect({4, 4, 16, 12}, Argb.White)
    painter.endClippingRegion()

    // Re-select the same mode after the renderer's explicit clip-mask blend restore.
    painter.setBlendingMode(mode)
    painter.fillRect({0, 0, BlendRestoreWidth, BlendRestoreHeight}, overlay)
    painter.resetClippingRegion()
}

func drawOverlapBlendSequence(painter: *Painter)
{
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(255_u8, 32_u8, 64_u8, 96_u8))
    painter.setBlendingMode(.Alpha)
    var path: LinePath
    path.start(4, 4)
    path.lineTo(28, 4)
    let pen = Pen.createSolid(Color.fromArgb(128_u8, 255_u8, 200_u8, 20_u8), 6)
    painter.drawPath(ref path, pen)

    // This translucently blends on the untouched background, exposing a stale overlap equation.
    painter.setBlendingMode(.Alpha)
    painter.fillRect({2, 10, 20, 8}, Color.fromArgb(128_u8, 240_u8, 40_u8, 10_u8))
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, BlendRestoreWidth, BlendRestoreHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var target = gpu.createRenderTarget(BlendRestoreWidth, BlendRestoreHeight)
    defer gpu.deleteRenderTarget(ref target)

    for mode in [BlendingMode.Alpha, BlendingMode.Copy]
    {
        let overlay = mode == .Copy ? Color.fromArgb(Argb.Zero) : Color.fromArgb(128_u8, 240_u8, 40_u8, 10_u8)
        var painter = Painter.create(gpu)
        painter.begin()
        painter.bindRenderTarget(ref target)
        drawClipBlendSequence(ref painter, mode, overlay)
        painter.unbindRenderTarget()
        painter.end()
        expect gpu.draw(ref painter)
        let actual = gpu.readRenderTarget(ref target, 0, 0, BlendRestoreWidth, BlendRestoreHeight)

        var expectedPainter: Painter
        expectedPainter.begin()
        drawClipBlendSequence(ref expectedPainter, mode, overlay)
        expectedPainter.end()
        let expected = renderCpu(BlendRestoreWidth, BlendRestoreHeight, ref expectedPainter)
        Testing.assertImagesNear(ref expected, ref actual, "blend.restore.clip.%", {maxChannelDelta: 2})
    }

    var painter = Painter.create(gpu)
    painter.begin()
    painter.bindRenderTarget(ref target)
    drawOverlapBlendSequence(ref painter)
    var sawStart = false
    var sawStop  = false
    for command in painter.commandBuffer
    {
        if command.op is .StartNoOverlap
        {
            sawStart = true
        }

        if command.op is .StopNoOverlap
        {
            sawStop = true
        }
    }

    Swag.require(sawStart and sawStop, "the translucent stroke did not exercise overlap mode")
    painter.unbindRenderTarget()
    painter.end()
    expect gpu.draw(ref painter)
    let actual = gpu.readRenderTarget(ref target, 0, 0, BlendRestoreWidth, BlendRestoreHeight)

    var expectedPainter: Painter
    expectedPainter.begin()
    drawOverlapBlendSequence(ref expectedPainter)
    expectedPainter.end()
    let expected = renderCpu(BlendRestoreWidth, BlendRestoreHeight, ref expectedPainter)
    Testing.assertImagesNear(ref expected, ref actual, "blend.restore.overlap", {maxChannelDelta: 3})
    gpu.end()
    Swag.require(device.stats().validationMessages == 0)
}
