#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core, Core.Math

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 32, 24)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var target = gpu.createRenderTarget(32, 24)
    defer gpu.deleteRenderTarget(ref target)
    gpu.bindRenderTarget(ref target)
    defer gpu.unbindRenderTarget()
    var painter = Painter.create(gpu)
    painter.begin()
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Navy)
    painter.end()
    expect gpu.draw(ref painter)
    let before = gpu.readRenderTarget(ref target, 0, 0, 32, 24)

    for rect in [Rectangle{12, 8, -4, 6}, Rectangle{12, 8, 4, -6}, Rectangle{12, 8, 0, 6}]
    {
        gpu.setScissorRect(rect)
        gpu.clear()
        let after = gpu.readRenderTarget(ref target, 0, 0, 32, 24)
        Swag.require(Slice.equals(before.pixels.toSlice(), after.pixels.toSlice()))
    }

    gpu.setScissorRect({7, 6, 8, 4})
    painter.begin()
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.fillRect({0, 0, 32, 24}, Argb.Crimson)
    painter.end()
    expect gpu.draw(ref painter)
    let cropped = gpu.readRenderTarget(ref target, 6, 5, 10, 6)
    Swag.require(cropped.width == 10 and cropped.height == 6 and cropped.pixelFormat == .BGRA8)
    assertPixel(cropped, 0, 0, Argb.Navy)
    assertPixel(cropped, 1, 1, Argb.Crimson)
    assertPixel(cropped, 8, 4, Argb.Crimson)
    assertPixel(cropped, 9, 5, Argb.Navy)
    Swag.require(device.stats().validationMessages == 0)
}
