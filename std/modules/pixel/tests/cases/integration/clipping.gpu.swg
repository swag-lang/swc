#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 96, 64)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    var target = gpu.createRenderTarget(96, 64)
    defer gpu.deleteRenderTarget(ref target)
    var layer = gpu.createRenderTarget(96, 64)
    defer gpu.deleteRenderTarget(ref layer)
    gpu.bindRenderTarget(ref target)
    defer gpu.unbindRenderTarget()
    var painter = Painter.create(gpu)

    // The completed mask becomes readable again and still clips ordinary drawing.
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Argb.Black)
    painter.startClippingRegion()
    painter.fillRect({8, 8, 32, 24}, Argb.White)
    painter.endClippingRegion()
    painter.fillRect({0, 0, 96, 64}, Argb.Red)
    painter.resetClippingRegion()
    painter.end()
    expect gpu.draw(ref painter)
    let result = gpu.readRenderTarget(ref target, 0, 0, 96, 64)
    Swag.require(result.pixelColor(16, 16) == Color.fromArgb(Argb.Red))
    Swag.require(result.pixelColor(64, 48) == Color.fromArgb(Argb.Black))

    // The mask must forget old coverage even where the new region's scissor cannot reach.
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Argb.Black)
    painter.startClippingRegion()
    painter.fillRect({0, 0, 16, 16}, Argb.White)
    painter.endClippingRegion()
    painter.resetClippingRegion()
    painter.pushClippingSurfaceRect({64, 32, 24, 24})
    painter.startClippingRegion()
    painter.clear(Argb.White)
    painter.endClippingRegion()
    painter.popClippingRect()
    painter.fillRect({0, 0, 96, 64}, Argb.Red)
    painter.resetClippingRegion()
    painter.end()
    expect gpu.draw(ref painter)
    let replaced = gpu.readRenderTarget(ref target, 0, 0, 96, 64)
    Swag.require(replaced.pixelColor(8, 8) == Color.fromArgb(Argb.Black))
    Swag.require(replaced.pixelColor(72, 40) == Color.fromArgb(Argb.Red))

    // A layer's own region must not replace or overwrite the region that clips the layer.
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Argb.Black)
    painter.startClippingRegion()
    painter.fillRect({0, 0, 32, 64}, Argb.White)
    painter.endClippingRegion()
    painter.bindRenderTarget(ref layer)
    painter.setColorMaskFull()
    painter.clear(Argb.Black)
    painter.startClippingRegion()
    painter.fillRect({48, 0, 32, 64}, Argb.White)
    painter.endClippingRegion()
    painter.fillRect({0, 0, 96, 64}, Argb.Red)
    painter.resetClippingRegion()
    painter.unbindRenderTarget()
    painter.drawTexture({0, 0, 96, 64}, layer.colorBuffer)
    painter.resetClippingRegion()
    painter.end()
    expect gpu.draw(ref painter)
    let nested = gpu.readRenderTarget(ref target, 0, 0, 96, 64)
    Swag.require(nested.pixelColor(16, 32) == Color.fromArgb(Argb.Black))
    let outsideParentRegion = nested.pixelColor(64, 32)
    Swag.require(outsideParentRegion == Color.fromArgb(Argb.Black),
                 Format.toString("layer escaped the parent clip with pixel %", outsideParentRegion.argb))
    Swag.require(device.stats().validationMessages == 0)
}
