#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

// A refused allocation leaves the active target usable and a failed layer submission can be
// followed by a normal frame recorded with the same painter and renderer.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 16, 16)
    defer gpu.deleteContext(ref context)
    gpu.begin(context)
    defer gpu.end()

    var target = gpu.createRenderTarget(16, 16)
    defer gpu.deleteRenderTarget(ref target)
    gpu.bindRenderTarget(ref target)
    defer gpu.unbindRenderTarget()
    var painter = Painter.create(gpu)

    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Argb.Navy)
    painter.end()
    expect painter.render()

    let oversizedWidth = cast(s32, device.maxTextureDimension() + 1)
    let refused = gpu.createRenderTarget(oversizedWidth, 1)
    Swag.require(not refused.colorBuffer.isValid())
    let size = gpu.targetSize()
    Swag.require(size.width == 16 and size.height == 16)
    assertPixel(gpu.readRenderTarget(ref target, 0, 0, 16, 16), 5, 5, Argb.Navy)

    var layer: Layer
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Argb.Red)
    layer.begin(ref painter, {width: oversizedWidth, height: 1})
    layer.end()
    layer.release()
    painter.end()
    requireError(try painter.render(), RenderResourceError)
    assertPixel(gpu.readRenderTarget(ref target, 0, 0, 16, 16), 5, 5, Argb.Navy)

    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Argb.Blue)
    layer.begin(ref painter, {width: 8, height: 8})
    painter.fillRect({0, 0, 8, 8}, Argb.Lime)
    layer.end()
    layer.draw({dstRect: {0, 0, 8, 8}})
    painter.end()
    expect painter.render()
    let recovered = gpu.readRenderTarget(ref target, 0, 0, 16, 16)
    assertPixel(recovered, 3, 3, Argb.Lime)
    assertPixel(recovered, 12, 12, Argb.Blue)
    Swag.require(device.stats().validationMessages == 0)
}
